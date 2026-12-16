# Backstage on staging's ShuttleForge (bootstrap)

**Status:** steps 1-2 and the keys-vault value APPLIED 2026-12-16 on the owner's go ("yes, yes,
yes, yes": push the branches, apply the link, create the key, accept the Cloudflare risk). The
applies ran locally from branch `infra/backstage-sf-bootstrap`; the staging plan passed
`plan_guard`.
- Staging: 1 added, 1 changed. Endpoint service `vpce-svc-0ee61a7d91783d1ce`; the SF NLB's
  PrivateLink enforcement is `off`; all three SF target groups are still healthy.
- Backstage root: 9 added, no replacement. Endpoint `vpce-012e1bafdeab24a61` is `available` in the
  host's subnet, and its connection is `available`. Also the private zone and record, the endpoint
  group with two ingress rules, the host's two egress rules, and the `keys-vault-key` shell.
- `backstage-vault-key.py --create` wrote VersionId `backstage-keys-vault-key-initial-000001`, and
  a rerun was refused.
- Post-apply plans: "No changes" on both roots.
- Not done: the host-side TLS check (left to Backstage's connection check, so no session runs a
  command on the production host); steps 3 (host replacement) to 6.
**Authority:** the owner, in Overcast's main session, 2026-12-16: "we're going to go with the
bootstrap with staging for expediency - we will need to migrate eventually", and "override
shuttleforge" (the bootstrap supersedes SF.11's Stage C gating for the first live provider
credential; Backstage log D-117). Decision record: O-023. Migration: DR-28.
**Counterpart:** the Backstage lead session (Backstage 2.0; its D88, D90 withdrawn, D-113,
D-116, D-117).

## What and why

Backstage's collectors take proxy leases from a ShuttleForge (SF). The owner chose the SF already
running in staging for now, instead of building a second one. Backstage proves who it is with a
token from Cryptkeeper, its own token issuer, which is based on Core's code. Inside AWS this needs no
tunnel or VPN. It needs four things:

| Need | How |
|---|---|
| Only the Backstage host reaches SF from the prod VPC | PrivateLink: an endpoint in the prod VPC whose security group admits the Backstage host only, on 9000 and 9050. Unchanged: 9000 also answers through the staging ALB behind Cloudflare Access, as it does today. |
| Privacy in transit | TLS at SF's internal NLB (existing listeners, `*.staging` certificate) |
| Caller identity | A Cryptkeeper token on the lease route; the lease credential on the proxy port |
| SF trusts Cryptkeeper | SF's key-set URL points at Backstage's published key set |

```
Backstage host (prod VPC, 10.1.10.0/24)
  -> interface endpoint (group: host only, 9000/9050)            [Backstage root]
  -> PrivateLink
  -> arclight-stg-int-sf NLB (TLS 9000/9050)                     [staging root]
  -> SF task :9000 / :9050
SF task -> https://backstage.arclight-complex.net/.well-known/jwks.json
        (SF's existing open egress, Cloudflare, prod ALB, host 8430)
```

## Admission (read at SF `5999bc0`, the build staging runs)

`shuttleforge/auth/jwt.py` fixes three things. The issuer is `https://core.internal` (l.21,
180-181). The audience is `shuttleforge-api` (l.22, 184-185). The algorithm is EdDSA only
(l.128). Only the key-set URL is a setting (`SHUTTLEFORGE_CORE_JWKS_URL`).

Cryptkeeper therefore signs with:
- `iss` `https://core.internal`, and `aud` `shuttleforge-api` as a string;
- EdDSA, with a `kid` that is in the published set. Every key in the set needs a `kid` and EdDSA
  (`auth/jwks.py:126-129`);
- the required claims `iss sub aud scope jti iat exp` (l.62) plus `principal_type` (l.234-238);
- `scope`, a string, granting `shuttlecraft.lease.issue`;
- no claim outside the published set (closed: l.36-40, 174-177);
- `sub` matching `^prn_` (l.223). For a service it is `prn_svc_<module>`, equal to the lease's
  `owner_module` (`api/leases.py:186-210`);
- `jti` fully matching `tok_[A-Za-z0-9_-]+` (l.31, 228);
- a lifetime within D-074's 900 s (Backstage uses 300 s), and `iat` no more than 60 s ahead.

Backstage checks its tokens against this list; Overcast does not. The internal review found that
Cryptkeeper at Backstage `f2a7711` already meets it.

Key set:
- SF refreshes every 300 s, and once more on an unknown `kid` (`auth/jwks.py:21`). A new key
  therefore works within about 5 minutes of being published, and an old key must stay published
  until its last token expires.
- `/ready`'s `arclight-core-jwks` entry is only a label for the generic `jwks` check
  (`api/ready.py:474`, not required).
- These make `jwks` `warn` and the rollup `degraded`:
  - an empty or unreachable key set;
  - a key set not refreshed for 900 s (`auth/jwks.py:22`).

  After 3,600 s no cached key authorizes anything (l.24). `deploy-service.yml` refuses anything
  but `ready`, so the key set must be live before SF is pointed at it.

The issuer string names Core, but after the switch SF trusts Backstage's keys only.
- Core's tokens no longer work on staging SF. Nerfherder, its only other caller, is at 0/0.
- Cryptkeeper's tokens never verify anywhere that fetches Core's keys.
- O-023 records this as deliberate.

## Overcast changes

### Staging root (this branch)
- `internal-tls.tf`:
  - `aws_lb.sf_internal` gets `enforce_security_group_inbound_rules_on_private_link_traffic =
    "off"` (in place; planned 2026-12-16). This matches the Bandersnatch admin NLB. In-VPC
    traffic is still filtered: the NLB's group admits Nerfherder only.
  - New `aws_vpc_endpoint_service.sf` on that NLB: this account only, no manual acceptance.
- `variables.tf`: `shuttleforge_jwks_url` (default empty = Core's internal key set; https and
  `/.well-known/jwks.json` enforced).
- `shuttleforge.tf`: the task's `SHUTTLEFORGE_CORE_JWKS_URL` takes that variable when it is set.
- `outputs.tf`: `shuttleforge_endpoint_service_name`.

Plans, read-only, 2026-12-16:
- As committed: 1 to add, 1 to change, 0 to destroy (the service and the NLB attribute). No other
  drift.
- With `shuttleforge_jwks_url` set and `shuttleforge_policy_enabled = true`: in addition, the SF
  base task definition is replaced. It changes the key-set URL and binds
  `SHUTTLEFORGE_POLICY_YAML_B64`.

### Backstage root (this branch)
`shuttleforge-link.tf`, the same shape as `bandersnatch-admin.tf`. It is created only when
`shuttleforge_service_name` is set:
- endpoint group `…-sf-endpoint`, admitting the host's group on 9000 and 9050;
- the host's egress to it on 9000 and 9050 (9100 stays closed);
- the interface endpoint in the host's subnet;
- a private zone for `shuttleforge-internal.staging.arclight-complex.net`.

That zone is the name on SF's certificate and the proxy endpoint SF puts in every lease. So both
the lease call and the CONNECT work unchanged from the host. The app, the Engine and Litestream
run with `network_mode: host`, so the host's group applies to all three. Only the app is meant to
call SF; the others would still need a token or a lease credential. The Portal bridge stays
limited to the source proxies (`host/backstage-firewall.sh`), so a CONNECT test from inside a
Portal container is dropped. No change touches user data, so the instance is not replaced.

### Policy tooling (this branch)
`scripts/sf-policy-write.py`:
- refuses a file whose SHA-256 differs from the handed-over one;
- writes base64(YAML) to `arclight/staging/shuttleforge/policy-yaml-b64`;
- prints only the hash, the size and the VersionId.

This is DR-16's mechanism. The author is now Backstage, because SF's code lives in the Backstage
repository.

### Prerequisite: Backstage's keys-vault key (shell and creator here; renderer on `infra/backstage-keys-vault`, which replaces the host)
Cryptkeeper seals its signing key with Backstage's keys vault. The vault reads a 32-byte key from
`PODBAY_KEYS_KEY_FILE` (`podbay/key_vault.py:35-39`), and production has none. Design:

- **Source of truth.** A Secrets Manager secret `arclight/backstage/prod/keys-vault-key` holding
  base64 of 32 random bytes.
  - Its own Terraform resource, with `prevent_destroy` and a 30-day recovery window.
  - Losing it makes every sealed secret unreadable. The owner also keeps one offline copy.
- **Value.** Generated and written by an owner-run script, which refuses if the secret already
  has a value, so a rerun can never orphan sealed data. It prints only the VersionId. The value
  never passes through a session.
- **On the host.** `backstage-render-secrets` decodes it to `/etc/backstage/keys-vault.key`:
  0400, owner `APP_UID`, length checked as 32. It runs at every start and deploy, like
  `categorization.capability`.
- **Instance replacement.** The renderer is a host file inside user data, so this change
  replaces the instance once:
  - The data volume survives (separate resource, `prevent_destroy`, stop before detach).
  - The root volume, and the rendered file on it, is rebuilt from Secrets Manager on first boot.
  - The apply needs `maintenance_egress = true`, a short outage, and a new instance ID.
  - It belongs in the Phase 0 / 2.0 deploy window: Backstage's 2.0 deploy waits for the
    protected copy anyway (owner rule).
- **Order.**
  - The value must exist before the replaced host starts, because the renderer stops on a
    missing secret.
  - The shell (`secrets.tf`, with `prevent_destroy`) and `scripts/backstage-vault-key.py` are on
    this branch. Applying them replaces nothing, and main never lacks the shell once it exists.
    Only the renderer change sits on the host-replacing branch.
  - The keys-vault branch must not merge before step 2's Backstage-root apply. Otherwise that
    apply replaces the host.
- **Backstage (pending, not yet in its compose file).** Its compose file mounts the file
  read-only into the app and sets `PODBAY_KEYS_KEY_FILE` to the mount path.
- **Backups.** A restore of the control store is useless without this key.
- **Phase 0.** The protected-copy runbook (branch `docs/backstage-protected-copy`) names the
  current instance ID and says the vault is not configured. Take the protected copy before the
  replacement, or make the runbook look the instance up by tag. The runbook and its restore drill
  must name this key.

## Backstage changes (not Overcast's)
- Compose environment: `PODBAY_SERVICE_TOKEN_ISSUER=https://core.internal` and the SF URL
  `https://shuttleforge-internal.staging.arclight-complex.net:9000`. These are literals in the
  release's compose file, not host-rendered, so no instance replacement.
- The vault key mount above.
- The signing-key create and rotate command.
- The policy file (path, commit, SHA-256).
- The enrollment tool for the pool and carriers (below).
- The lease client.

## Carrier enrollment
Before leases can succeed:
- the pool named in the policy must exist in SF;
- the owner's carrier endpoints must be enrolled in it.

The credentials come from the owner's private store and must not pass through any session. The
shape:
- Backstage writes an enrollment tool against SF's operator API, which it owns now.
- The owner runs it on their PC. It reads the owner's local file, fetches the operator token from
  Secrets Manager with the owner's AWS credentials, and calls SF through
  `shuttleforge.staging.arclight-complex.net`: the staging ALB to SF :9000, behind Cloudflare
  Access, using the Access service token.
- It prints only counts and IDs.

To check before use:
- that the Access app admits the service token for this name;
- that SF's operator routes answer through the ALB.

If either fails, the tool runs as a one-off ECS task in staging instead.

The carriers see staging's NAT address. If they use IP allowlisting rather than a user and
password, the owner adds that address.

## Order and gates
Steps 1-2 are inert and can be applied any time on the owner's go. Steps 4-6 wait for Backstage.

1. Staging apply (this branch): endpoint service and NLB attribute. Read back the service name.
2. Commit the service name as `shuttleforge_service_name`'s default, then apply the Backstage
   root. Check: the endpoint is `available`, and from the host (SSM, read-only) the name resolves
   to the endpoint and TLS on 9000 verifies. `/ready` on 9000 answers 200.
3. Keys-vault key:
   - the shell, applied with step 2;
   - `backstage-vault-key.py --create` writes the value, and the owner keeps an offline copy;
   - in the Phase 0 / 2.0 window, the renderer branch's apply replaces the host.
   Then the owner deploys the Cryptkeeper build, and Backstage creates its signing key.
   Check: `https://backstage.arclight-complex.net/.well-known/jwks.json` answers 200 with at least
   one EdDSA key, from outside and from SF's network.
4. Policy: `sf-policy-write.py` dry run, then `--write` on the owner's go. Receipt: commit, path,
   SHA-256, VersionId.
5. Commit `shuttleforge_jwks_url` and `shuttleforge_policy_enabled = true` as the variables'
   defaults, not local tfvars only. Otherwise PR plans show a revert, and an apply from a clean
   checkout undoes the switch.
   - Staging apply: the base revision is replaced.
   - SF deploy through `deploy-service.yml`; the owner approves it (O-022), and leases are voided.
   - Gate: `/ready` `ready`; `jwks` `ok` with Backstage's key count; the task log's
     `policy_sha256` equal to the handed-over hash.
6. The owner runs carrier enrollment. Backstage runs its lease and TLS-proxy test from the app
   (CONNECT over TLS to 9050 from curl_cffi and from Chromium, not from a Portal container) before
   any collector depends on it.

**Rollback:**
- Step 5: set the defaults back, apply and deploy. Revisions registered before the switch carry
  Core's key-set URL, so after step 5 a rollback to one of them (including today's recorded
  rollback revision) makes every Backstage token fail. The recorded rollback revision moves to the
  first revision after the switch.
- Steps 1-2: unset the variable and destroy. Both are inert without callers.

## Limits and risks
- **Staging is production** (D-059 §9). Each SF deploy is a short outage and voids leases (O-2).
- **SF's trust now runs through Cloudflare (accepted for the bootstrap by the owner,
  2026-12-16).**
  - SF used to fetch Core's keys inside the VPC. It now fetches Backstage's over the internet,
    through Cloudflare and the prod ALB.
  - Anyone who can change what that URL returns can mint lease tokens for staging SF: the
    Cloudflare account, a Worker or rule on the zone, a WAF skip.
  - Backstage's own front door (sessions, Entra sign-in) already trusts the same Cloudflare
    account. Backstage's `service_key_set.py` header says the route is exposed to SF "by network
    rule only"; that no longer holds.
  - Hardening if wanted: Backstage writes the key set to an S3 object. SF reads it through
    staging's S3 gateway endpoint, and a bucket policy limits reads to that endpoint and writes to
    the host's role. The URL still passes `shuttleforge_jwks_url`'s check.
- **SF depends on Backstage being up.** If the key set is unreachable for more than 900 s (a host
  replacement, the Phase 0 window), SF is `degraded`. `deploy-service.yml` then refuses SF deploys
  until Backstage is back. After 3,600 s, new tokens fail. Backstage is SF's only caller, so
  nothing else is affected. Idle-stop is off (O-012 note).
- **Source addresses.** Through PrivateLink, SF sees NLB addresses, not the host's. Admission is
  the token and the lease credential only.
- **9100.** The endpoint service carries the NLB's 9100 listener too. The consumer group closes
  it, and only this account can create an endpoint.
- **Nerfherder.** Re-enabling it on staging needs either Core's keys back (ending this
  bootstrap) or an SF that trusts more than one issuer. DR-28's move removes the conflict.
- **Cost.** About $7.30 a month for the endpoint plus $0.01/GB. No new NLB.

## Deferred
DR-28: Backstage's ShuttleForge moves to its own home in the prod network, built from Backstage's
image, with PostgreSQL in Backstage's own deployment (Backstage D-116). Cryptkeeper then uses
Backstage's own issuer name. Staging SF returns to Core's keys or to retirement.
