# Overcast Decisions (O-series)

Infrastructure decisions made within Overcast. Platform decisions (D-series) live in arclight-complex.

---

## O-001: Environment parameterization in dbbootstrap

**Date**: 2026-07-02 | **Commit**: `419cc24`

bootstrap.sql and entrypoint.sh must use an `ENVIRONMENT` variable for all role/database name suffixes. No hardcoded `_staging` or `_prod`.

**Trigger**: Prod database bootstrap created `core_staging` databases instead of `core_prod` because the SQL had hardcoded `_staging` suffixes.

**Implementation**: `ENVIRONMENT` env var injected by task definition, passed to psql via `-v env="$ENV"`. SQL uses `:'env'` interpolation with `format(%I)` for safe identifier quoting.

---

## O-002: coturn self-hosted on EC2 (D-062 implementation)

**Date**: 2026-07-08 | **Commit**: `9148a85` (implemented), `d441a5d` (rolled back)

Self-hosted coturn on EC2 t3.micro with Elastic IP, per-environment. Twilio rejected because media relay metadata is an unnecessary external surface.

**Historical status at `d441a5d`**: Rolled back after 4 failed apply cycles due to unspec'd OS/package/systemd interactions; specification was required before reimplementation. This is not the current wiring status: `terraform/envs/staging/main.tf:934` at `5c3a93c` wires the coturn module. The July 10 deployment snapshot records subsequent deployment; this documentation reconciliation does not reverify it live.

**Superseded (2026-10-21)**: the coturn instance and module were removed from staging with Podbay (O-011). D-062 has no consumer in v1: Podbay, its only consumer, is deferred to v2 (D-071).

---

## O-003: Podbay controller on Fargate, not EC2

**Date**: 2026-07-08 | **Commit**: `56acd3e`

INFRASTRUCTURE_SPEC originally said Podbay controller runs on EC2 capacity provider. Amended to Fargate. The controller is a stateless FastAPI service (JWT validation, session management, ecs:RunTask calls) — no host-level access needed. awsvpc networking provides identical VPC connectivity regardless of capacity provider.

**Impact**: Uses existing `ecs-service-fargate` module. No new module needed.

**Superseded (2026-10-21)**: the Podbay controller and its substrate were removed (O-011); Podbay is deferred to v2 (D-071).

---

## O-004: CI/CD hybrid ownership model

**Date**: 2026-07-02 | **Commit**: `4380e48`

4 workflows per D-059:
- `terraform-plan.yml` (on PR) — plan + PR comment
- `terraform-apply.yml` (on push to main) — auto-apply staging
- `deploy-service.yml` (workflow_dispatch) — manual service deploy
- `build-and-push-image.yml` (workflow_dispatch) — Overcast-owned images only (dbbootstrap)

Module repos own build/test. Overcast owns deploy. The original restriction on cross-repo workflow triggers was extended by O-009's `repository_dispatch` deployment path. O-022 (2026-11-23) removed that path again.

---

## O-005: ALB Cloudflare-only restriction on staging

**Date**: 2026-07-02 | **Commit**: `7a9f6e0`

Staging ALB restricted to Cloudflare IPv4 (15 CIDRs) + IPv6 (7 CIDRs). Previously open to 0.0.0.0/0.

**Trigger**: D-059 §9 staging hardening. ACM certs are CT-logged, making `*.staging.arclight-complex.net` hostnames discoverable. ALB restriction is the compensating control.

---

## O-006: Shared vs per-environment resource split

**Date**: 2026-07-02 | **Commit**: `7772f36`

Account-level resources (ECR repos, GitHub OIDC provider, CloudTrail, budget) are owned by staging's Terraform state. Prod references them via data sources and skips creation (`create_oidc_provider = false`, `create_cloudtrail = false`, `create_budget = false`).

**Rationale**: Single AWS account. Creating duplicates would fail (OIDC provider, ECR repos) or waste money (second CloudTrail trail).

---

## O-007: RDS managed secret lacks host/port

**Date**: 2026-07-02 | **Commit**: `9993d0c`

`manage_master_user_password = true` stores only `username` and `password` in the managed secret — NOT `host`, `port`, or `dbname`. The `:host::` JSON key extraction syntax fails.

**Fix**: PGHOST and PGPORT injected as environment variables from `module.rds.instance_address`, not extracted from the secret.

---

## O-008: dbbootstrap image tag convention

**Date**: 2026-07-02

dbbootstrap image uses fixed version tags (v1, v5). NOT git SHA tags. ECR immutable tags mean wasted tags (v2-v4 during CRLF/AL2023 debugging) are permanent.

Image recorded on 2026-07-02: `arclight/dbbootstrap:v5` (parameterized for multi-environment).

---

## O-009: Self-serve deploy pipeline via repository_dispatch

**Date**: 2026-07-10 | **Commits**: `8a6b777` (pipeline), `5ebb25c` (env-context fix), `d1c9b7f` (ignore_changes)

**Superseded in part by O-022 (2026-11-23):** the `repository_dispatch` path is removed. `deploy-service.yml` is manual only, and its `deploy` job waits for the owner's approval. The digest pinning, the Terraform coexistence and the health check below still hold.

`deploy-service.yml` supports both `workflow_dispatch` (manual) and `repository_dispatch` (cross-repo, type `deploy-service`). Module repos self-serve deploys: push image to their ECR repo, then fire one dispatch call. The workflow verifies the image, registers a new task def revision, updates the ECS service, waits for stability, and health-checks through the Cloudflare Access gate.

**Boundary**: Modules own build/push (their repo, their OIDC push role). Overcast owns deploy (registers task def, updates service). This extends O-004's hybrid ownership — the pipeline is the mechanism.

**Terraform coexistence**: The `ecs-service-fargate` module uses `lifecycle { ignore_changes = [task_definition] }` on `aws_ecs_service` so `terraform apply` does not revert pipeline-deployed images. Terraform still owns `container_definitions` (secret ARNs, roles, env, log config); cpu/memory/secret changes register a new revision the next deploy picks up as its base. Conditional `ignore_changes` is impossible (lifecycle takes only literals) — always-ignore is correct because every service is CI/CD-deployed.

**Auth (open platform decision, deferred to arclight-complex)**: Cross-repo dispatch currently requires a token with dispatch access to arclight-overcast. Recommended: an org-wide GitHub App. Health checks use a Cloudflare Access service token (GitHub secrets `CF_ACCESS_CLIENT_ID`/`CF_ACCESS_CLIENT_SECRET`).

**Gotchas (earned)**: GitHub `env` context is invalid in job `name:`/`environment:` keys — using it silently fails workflow compilation and registers zero triggers (the tell: workflow name renders as the file path). `repository_dispatch` needs a nested JSON payload, not `gh -f` bracket keys. Secrets set via PowerShell pipe carry trailing whitespace.

**Prod**: staging only. Prod deploys remain operator-applied per D-059 §6 until a manual-approval gate is added.

**Auto-apply status (debt, 2026-07-10)**: The *auto-apply* half of the CI/CD model — `terraform-apply.yml` (auto-apply staging on merge, per O-004) — is currently NON-FUNCTIONAL: CI's pinned Terraform (`~> 1.5`) rejects a cross-variable `validation` block, and `core_image_tag` has no default while `terraform.tfvars` is gitignored, leaving CI no value to plan with. Applies this session were run manually with admin credentials. A definitive deployment / staging / CI model is being scoped next session and the fix lands with that rework — tracked debt, not a ratified O-decision.

**Evidence qualification, 2026-10-03**: The preceding paragraph preserves the July failure report. The workflows still contain the version constraint and staging input requirements, but the resolved CI version and present failure status were not tested in this documentation update. Do not infer the exact installed Terraform version from the constraint alone. The deployment-model repair remains open; corporate path exclusions are not that repair.

---

## O-010: Separate corporate identity bootstrap and state

**Decision / execution date**: 2026-09-30 | **Recorded here**: 2026-10-03 | **Authority**: User-directed Entra management setup and explicit approval of the single Graph grant.

Corporate identity configuration lives under `terraform/corporate/`, outside staging/prod roots. Its backend is `arclight-corporate-terraform-state-650880817826`, with distinct `state/terraform.tfstate` and `entra/bootstrap/terraform.tfstate` keys. This adds a corporate boundary to O-006; it does not move existing shared deployment resources or grant staging roles access to corporate state.

The bootstrap identity remains administrator-owned and human-administered. Terraform stores only its public certificate and declares `Application.ReadWrite.OwnedBy`; administrator consent is separate and was granted after user approval. Private certificate material and passwords stay outside the repository/state. Later automation-managed application configuration belongs in a separate root with deliberately assigned ownership and individually reviewed imports. The bootstrap does not grant user/group/role/Conditional Access or subscription administration.

Corporate CI performs validation and mocked boundary tests without credentials or backend access. Existing staging plan/apply workflows exclude corporate paths; no corporate auto-apply is enabled. These are source properties, not evidence of a hosted CI run.

**Evidence**: September 30 provisioning, authenticated no-change plans and certificate-authenticated inventory reads are recorded in the [service registry](service_registry.md). No live check or additional apply occurred during this documentation update. See the [management design](specs/entra-management.md) and [runbook](runbooks/manage-entra.md).

## O-011: Podbay removed from staging

**Decision**: Owner, 2026-10-21, relayed first through Core's deploy-plan coordination and then confirmed directly to Overcast. | **Recorded**: 2026-10-21.

Podbay support is withdrawn. Overcast stops the Podbay controller immediately and removes Podbay's staging infrastructure through a reviewed Terraform change, with final snapshots taken before any data is deleted.

**Executed 2026-10-21**: `aws ecs update-service --cluster arclight-staging --service arclight-podbay-staging --desired-count 0` at 17:27:18Z; `services-stable` confirmed desired 0 / running 0 at 17:27:19Z. Previous revision `arclight-podbay-staging:9`. No Terraform changed; `var.podbay_desired_count` still defaults to 1, so **a `terraform apply` of the staging root before the removal change lands would restart the controller**. Operators must not apply staging until O-011's removal PR is merged or must pass `-var podbay_desired_count=0`.

**Removal scope (staging root, `terraform/envs/staging/main.tf` at `9dea289`)**: `module.podbay_service` (l.884), workspace task definition and roles (l.634–700), controller task role and policies (l.701–826), security-group rules between Podbay and Core and for workspaces (l.564–632, 790–809, 947), the S3 export bucket and its configuration (l.827–883), `module.coturn` (l.934, D-062), `dbbootstrap_podbay_pw` (l.252), the Podbay entries in the secrets module and ECR list, the workspace subnets if nothing else uses them, and the EC2 capacity provider (l.159, 229) if no other EC2-backed workload is planned. Prod has no Podbay services; its substrate entries are removed in the same change set.

**Data disposition (owner, 2026-10-21)**: snapshot, then delete. A final RDS snapshot before the `podbay_staging` database and role are dropped; the S3 export bucket's object listing recorded and contents copied or deliberately abandoned before the bucket is destroyed; secret shells deleted with the standard recovery window. *Superseded the same day by the owner's process ruling below: no snapshot or archive was kept, and the `podbay_staging` database and role were left in place.*

**Platform record**: D-062 (coturn) and the Podbay sections of D-056 / INFRASTRUCTURE_SPEC are Complex-owned. Overcast removes the implementation; the platform decision that retires them is the owner's to route through Complex. Core will disable Podbay principals and clients on staging Core separately. *Platform status at arclight-complex `48c1715` (2026-11-10): D-071 (ratified 2026-10-21) defers Podbay to v2, and no Podbay deployment, image build, integration gate or smoke test is a v1 target. D-062 carries no status of its own; reported to Complex.*

**Process (owner ruling, 2026-10-21)**: no spec/plan/review cycle; the data is staging-only with no retention value, so no snapshot or archive is kept. The removal is one Terraform change bundled with Core's deploy prerequisites (`CORE_TRUSTED_PROXY_CIDRS` from the Cloudflare locals, ECS container check on `/health`, 30 s target-group deregistration delay, NF/SF `core-client-secret` shells), reviewed by plan output and applied by the owner (DR-1). Applied 2026-10-21 (staging 6/6/74 after the ECR pre-step, prod 7/6/31); receipt in PROJECT_STATE. The `podbay_staging` database and role are left in place (harmless; the bootstrap image still creates them for new environments).

## O-012: Overcast hosts Backstage as a prototype platform application

**Decision**: Owner, 2026-10-21, in answer to Overcast's hosting response. | **Recorded**: 2026-10-21.

Backstage (the owner's bootstrapped analyst application; repository `arclightintel-dev/podbay`, a legacy name unrelated to the removed Podbay platform substrate) is hosted by Overcast on AWS as a **prototype platform application**, not a module and not a separate tenant. The owner's rulings:

1. **Same account, not walled off.** Backstage lives in the existing account `650880817826`, in the existing prod VPC behind the existing prod ALB (which already holds the `*.arclight-complex.net` certificate and runs nothing). A separate Terraform root `terraform/envs/backstage/` references the prod VPC and ALB through data sources, so Backstage changes never touch the prod root's state. D-059 position 5's account-separation trigger is acknowledged and consciously deferred by the owner.
2. **Egress is enforced by proxy, not by a firewall product.** The app's own proxy rule is primary; the host's security group permits egress only to the proxy provider, the Anthropic API, Entra and AWS endpoints. ShuttleForge is the intended enforcement point once it is deployed: Backstage's proxy setting moves to SF's lease API and the host's egress narrows to SF's security group. Backstage becomes SF's first consumer.
3. **Windows installers signed with Azure Trusted Signing; macOS out of scope.**
4. **Identity**: direct Entra ID in tenant `27564b9c-b516-4bc4-9aa5-5692a38a1116` with app roles for ops/operator/dev/admin. *Amended 2026-10-21 by O-014: a new registration `arclight-backstage` is created by the applications root rather than reusing the existing Dex-era `backstage` registration (owner confirmation to both Overcast and Backstage).* Core-brokered login is not available in v1 (Core is not an OpenID provider).
5. **Backups**: Litestream continuous replication to S3 plus weekly EBS snapshots with 30-day retention.
6. **Cost posture**: smallest host that serves three analysts (`t3.large` to start), idle-stop with scheduled start, wake-on-request later if wanted. No new VPC, NAT or load balancer. *Amended 2026-10-21 (manifest receipt OW-2): `t3.xlarge` with a Portal concurrency cap of 3 and unlimited credits, because each Portal container is capped at 2 CPUs and 2 GiB and the 12.7 GB corpus needs page cache; the idle-stop posture is unchanged.*
7. **Cutover window is open now.** Overcast starts as soon as Backstage delivers its deployment manifest; the host is specified inside the implementation PR rather than in a separate spec cycle (owner's ruling on ceremony, as for O-011).

**Platform record**: Complex is to be told that Backstage is hosted as a prototype application outside the module charter; no D-series decision is required for Overcast to proceed on the owner's direction.

**Implementation note (2026-10-21).** Backstage's deployment manifest was accepted with changes and its app-change spec, reviewed by Overcast, was signed by the owner (Backstage `aws/hosting` `fcc39ec`). Owner decisions recorded since: OW-2 `t3.xlarge` with a Portal cap of 3 (amends item 6); OW-6 five interface endpoints in one AZ, owned by the prod root, which makes them every prod workload's only path to Secrets Manager, SSM and CloudWatch metrics until a second AZ is added; D16 idle-stop never stops a running job or an open Portal; D19 no Cloudflare Access gate in v1; D15 the PC stays as warm standby for 14 days; **D14a the Desktop installer ships unsigned first**, signing following once Trusted Signing validation clears, which amends item 3's timing and supersedes the hosting response's condition that installers be signed before the download link appears. The Backstage root (`terraform/envs/backstage`) owns its three ECR repositories, an exception to O-006 because nothing else uses them. Reviewed before implementation by Astra and an Opus internal review (both GO-WITH-CHANGES, reconciled).

**Owner decision (2026-10-23): always on.** Asked how the host starts after an idle-stop, the owner chose always-on ("Just do always on") over a wake-on-login front door or a Kubernetes cluster. `idle_stop_enabled` now defaults to `false`; the idle alarm, busy publisher and weekday 07:00 start stay in place, so turning idle-stop back on is one variable. Cost: the `t3.xlarge` runs 730 hours a month (about $121 on demand, plus unlimited-credit charges if CPU stays above baseline) instead of working hours only. D16 still governs if idle-stop returns.

## O-013: Nerfherder staging wiring under D-072

**Authority**: platform decision D-072 "Nerfherder Staging Deployment Enabled (staging only)", ratified by the platform owner 2026-10-21, `arclight-complex@020ef5d` (`platform/DECISIONS.md` l.1445-1455). | **Recorded**: 2026-10-21, as D-072 paragraph 2 requires before anything is scheduled.

Overcast will provision Nerfherder on **staging only**, exactly D-072's list and nothing more:

- a security group with egress to Core (port 8000) and to ShuttleForge (lease API 9000 and proxy ports 9050/9100), with the matching ingress rules on the Core and ShuttleForge groups;
- an execution role and a task role (S3 access through IAM, no static keys);
- a log group `/arclight/staging/nerfherder`;
- an ECS task template with `desired_count` 1, stop-then-start deployment (`deployment_minimum_healthy_percent` 0 / `maximum_percent` 100, obligation O-2 on the Fargate module) and `stopTimeout` of at least 35 seconds;
- an OIDC push role scoped to repository `arclightintel-dev/arclight-nerfherder`, branch `main`;
- a dedicated artifact bucket;
- the secret shells Nerfherder names: `arclight/staging/nerfherder/database-url` (exists; runtime, new DML-only role `nerfherder_app_staging`), `arclight/staging/nerfherder/migration-database-url` (owner role `nerfherder_staging`), `arclight/staging/nerfherder/core-client-secret` (exists);
- one-off task families for migrations and bootstrap.

**Out of scope (D-072 paragraph 3)**: production; any new seam or contract; more than one replica; Podbay integration (Podbay withdrawn, O-011).

**Preconditions carried (D-072 paragraph 4)**: D-059 section 9 in full (no real source registration, provider credential or live collection plugin on staging until the section 6 postures hold; the staging restore drill, R3, remains the open posture; **completed 2026-10-24 as V-1**, see `docs/runbooks/restore-rds.md`); Nerfherder's own constraints (one secret-bearing `role=all` task; ShuttleForge as the required egress route, which means NF's egress is fail-closed only once SF is deployed); the platform `/ready` status-code convention for the task health check; TLS to RDS is already enforced (`rds.force_ssl` = 1).

**Sequencing (D-072 paragraph 5)**: Nerfherder's P3.5 plans are awaiting the owner's GO; NF's wiring change in this repository follows that GO; the apply is owner-authorized (DR-1). Nothing is scheduled by this record. *Status 2026-11-10: N-G1 and its follow-up are applied and N-G2 is complete; see [the wiring proposal](proposals/nerfherder-staging-wiring.md).*

**Correction**: Overcast's P3.5 answer 16 cited "D-056 section 15". The deferral lived in the Overcast charter's Deferred list (amended by D-072) and in the infrastructure spec's "What NOT to Build Yet" section 15, which still lists Nerfherder and remains accurate for production. D-072 amends the charter entry only.

## O-014: Entra applications root creates the Core staging and Backstage registrations

**Decision**: Owner, 2026-10-21 (create new registrations for both applications rather than adopt the existing ones). | **Recorded**: 2026-10-21.

`terraform/corporate/entra/applications/` is the automation-authenticated root the bootstrap specification anticipated. It runs as `arclight-overcast-entra-management` through certificate authentication, refuses any other caller, and **creates** `arclight-core-staging` and `arclight-backstage` with their redirect URIs, optional ID-token claims (`email`; `amr` for Core's direct MFA verification), Backstage's four app roles with assignment required, and the delegated `openid`/`email`/`profile` Graph scopes. State key `entra/applications/terraform.tfstate`.

This supersedes, for these two applications only, O-012 item 4 ("the existing `backstage` registration") and O-010's expectation of "individually reviewed imports": creation by the owning identity needs neither an ownership transfer, which `Application.ReadWrite.OwnedBy` cannot perform, nor an import. The pre-existing `Arclight Core Staging` and Dex-era `backstage` registrations are untouched and are the administrator's to retire after Core's broker is bound and Backstage has cut over. Nothing links users to the old registrations yet (Core's personal-account link is retired under its tranche D5; Backstage's links are keyed to the Dex issuer).

Outside the root, by the administrator: client secrets straight into Secrets Manager shells (never in state), admin consent, app-role assignments (owner to `admin` first), Conditional Access, the Cloudflare Access identity provider. Service-principal owners are declared exactly and reconciled by the provider; the runbook records the drift rule.

**Reviews before implementation (2026-10-21)**: Astra (codex `gpt-6-astra`, read-only) GO-WITH-CHANGES, blocking finding the `amr` claim (verified against Core `api/routes/auth.py:355-382` and Microsoft's optional-claims documentation); Opus internal review GO-WITH-CHANGES; both reconciled in the plan record.

**Applied 2026-10-21 21:24:11Z to 21:24:26Z** on the owner's go: 14 resources created, post-apply plan clean, Graph read-back matched the declared shapes; IDs in the [service registry](service_registry.md).

## O-015: CloudTrail log protection under D-075

**Authority**: platform decision D-075, ratified by the owner 2026-10-23 (recorded on arclight-complex PR #14), closing Overcast debt DR-13. | **Recorded**: 2026-10-23.

The staging-owned account trail (O-006) and its bucket implement D-075 in `terraform/modules/observability`:

1. **No expiry.** The lifecycle rule `archive-logs` replaces `expire-old-logs`: nothing is expired, current or noncurrent. Objects of at least 128 KB move to Glacier Deep Archive after `cloudtrail_archive_days` (90). Smaller objects, which is nearly every CloudTrail file (July 2026 averaged about 3.5 KB), stay in Standard. That is the S3 default (`transition_default_minimum_object_size = "all_storage_classes_128K"`), kept deliberately: Deep Archive bills each object as at least 40 KB and adds a 12-48 hour restore to every investigation. Complex was asked to align D-075 item 1's wording.
2. **Log file validation on** (digest files under `AWSLogs/<account>/CloudTrail-Digest/`).
3. **Multi-region trail**, management events.
4. **Object Lock, governance mode, 365-day default retention** (`cloudtrail_lock_days`). Enabled on the existing versioned bucket; it cannot be disabled afterwards. The default applies to new versions only, so existing versions get an explicit governance retention (runbook `cloudtrail-log-protection.md`). Lock survives storage-class transitions, and lifecycle cannot delete a locked version. On 2026-10-23 only `john-admin`, through the `Administrators` group's `AdministratorAccess`, holds `s3:BypassGovernanceRetention`; no CI, routine or task role does. No separate `PutBucketPolicy` or `PutLifecycleConfiguration` deny is added: D-075 does not require one, and governance lock covers locked versions.
5. **Staging gate.** The D-059 §6 CloudTrail no-deletion posture holds once items 1-4 are applied on staging and recorded here. V-1 gates staging independently.

The apply is targeted at `module.observability`, so the unrelated task-definition churn on the Terraform-tracked Core task definition is not applied with it.

**Applied on staging 2026-10-23 23:59:12Z to 2026-10-24 00:00:27Z** on the owner's go (relayed by Complex, confirmed first-hand in Overcast's session): 1 added (Object Lock configuration), 2 changed (trail, lifecycle), 0 destroyed; post-apply plan of the module: no changes. Verified live: `ObjectLockEnabled: Enabled`, default `GOVERNANCE` 365 days; lifecycle `archive-logs` with no expiration and `all_storage_classes_128K`; trail `IsMultiRegionTrail` and `LogFileValidationEnabled` true; first digest 00:26:56Z with no delivery error; a new log (00:57Z) carries `GOVERNANCE` until 2027-10-24T00:57Z; `us-east-2` and `ap-southeast-2` log prefixes appeared. Existing versions (120,294 listed at 00:01:31Z): explicit `GOVERNANCE` retention until 2027-10-24T00:00:00Z applied 2026-10-24 01:00:28Z to 04:39:18Z (one `PutObjectRetention` per version); 2 refused, both logs written after enablement (10-24 00:00Z and 00:05Z) whose default retention is already later (S3 refuses to shorten it); spot-checked June, both V-1 files, July, August, September, October and the digest prefix, all `GOVERNANCE` until 2027-10-24. **D-075 is complete on staging.**

## O-016: Prod substrate reduced to what Backstage runs on

**Authority**: the owner's v1 decision (no production environment in v1), and the owner's go on 2026-11-09 ("if it's needlessly costing me money then let's remove prod"; "yes. go ahead. hit it"). Closes DR-19 and DR-11. | **Recorded**: 2026-11-09. Plan: [prod-substrate-reduction.md](proposals/prod-substrate-reduction.md), PR #62.

`terraform/envs/prod` (applied 2026-07-02 under D-056/D-058) now keeps only what `terraform/envs/backstage` reads:
- the VPC with its NAT and endpoints;
- the ALB with both listeners and its security group;
- the alarm topic, plus the ALB 5xx alarm.

Removed:
- the unused RDS instance, with a final snapshot;
- the empty ECS cluster and its Cloud Map namespace;
- 18 service and dbbootstrap secret shells (30-day recovery window);
- six SSM parameters, seven never-used or July-only IAM roles, the dbbootstrap/dbverify tasks;
- the core and shuttleforge target groups and their rules;
- the three RDS alarms.

Saving about $72/month. A production deployment after v1 starts from D-056, not from this root's history.

**Applied 2026-11-09:**
- **P0** (20:27:07Z, manual): deleted the hand-made duplicate listener rules at priorities 2 and 3 by ARN (`…/0aabb9a3364a8721`, `…/9ff89e086a39ff68`), leaving 4, 6, 100 and the default.
- **P1** (20:27:40-20:29:04Z, at `a537c0e`): `deletion_protection` off (1 changed), and the alarm-topic email subscription re-created (1 added). The July subscription had expired unconfirmed, so Backstage's alarms reached no one from the cutover until the owner confirms.
- **P2** (20:29:34-20:40:10Z): 71 destroyed, 0 added, 0 changed, exactly the reviewed set. The RDS deletion took 10m32s.

**Verified (P3):**
- Final snapshot `arclight-prod-final-fcf44ee8` is available (50 GB, encrypted, `aws/rds`).
- The instance is gone; the cluster is INACTIVE.
- The ALB has only Backstage's rule 100 and the default.
- The prod plan and the Backstage root plan both show no changes; Backstage `/ready` is `ready`.

**Restore:**
- `restore-db-instance-from-db-snapshot`, then `modify-db-instance --manage-master-user-password`.
- Secret shells are restorable for 30 days.

## O-017: Consumer services get no internet egress by default

**Authority**: the owner's ruling, 2026-11-10 ("4. absolutely", on Overcast's proposal while C-G7 was being scoped). | **Recorded**: 2026-11-10. Spec: [nf-egress-lockdown.md](proposals/nf-egress-lockdown.md).

**The rule:**
- A service that Overcast deploys has **no permitted direct internet egress from its task ENI** unless it is explicitly granted. This is enforced in the service's security group; shared NAT routes may remain for the services that are granted egress (wording per codex-2's review).
- Its security group names only what the service needs: other services' security groups, interface endpoints and the S3 gateway prefix list.
- The Fargate module's `443 → 0.0.0.0/0` rule becomes opt-in (`internet_egress`, default `false`).

**Explicit exceptions, by the owner:**
- **Core** keeps internet egress.
- **ShuttleForge** keeps it. It is ShuttleForge's job to reach the internet for its consumers (DR-15).

**Why.** A consumer's "only through ShuttleForge" posture (Nerfherder's `NERFHERDER_EGRESS_MODE=sf_required`) must hold in the network, not only in the consumer's configuration (C-G7, DR-20).

**Consequences:**
- New consumer modules start with no internet egress. Their manifest's egress list is the contract, and any change to it is a change request to Overcast.
- The dbbootstrap group (operations tooling) was outside the rule's scope until the owner extended it on 2026-11-11 (D-078 follow-up; PR #106): it now has no internet egress.

**Addendum (2026-11-11): D-078 makes this the platform's egress record.** D-078 (Complex `main` `f75b3c0`, owner ruling 2026-11-11) puts operational traffic only through ShuttleForge.
- §2 has each module declare its non-operational egress to Overcast, which records it here.
- §4 has security groups allow only that egress plus ShuttleForge, and Overcast verifies it from live state before a module first carries operational traffic.
- §5 makes Backstage's proxy allowlist a recorded v1 exception.

**Declared egress register** (live security groups, read 2026-11-11):

| Module | Live egress | D-078 status |
|---|---|---|
| Nerfherder | interface endpoints and S3 gateway (443), Core NLB (443), SF NLB (9000/9050/9100), RDS (5432), its own group (8100, probes) | **Conforms** (§4; D-072 §2; checked by ShuttleForge's C-G7) |
| ShuttleForge | all TCP to anywhere (DR-15), RDS | **§2**: the carrier egress the rule routes through |
| Core | 443 to anywhere (O-017 exception), RDS | Declared non-operational (§2: brokered identity providers, AWS APIs). **Recorded under D-078 §4's pinning clause** (Complex `8a5d400`, owner-approved 2026-11-11): IdP endpoints can't be pinned by address and Core carries no operational traffic, so the broader 443 egress is allowed. Domain-level filtering is v2 hardening |
| Bandersnatch | 443 to anywhere (O-019), S3 and DynamoDB gateways, interface endpoints | Declared non-operational (§2: Microsoft 365 Graph mail for its own function); it serves downloads inbound. **Recorded under D-078 §4's pinning clause** (`8a5d400`): the Graph endpoints can't be pinned by address and it carries no operational traffic, so the broader 443 egress is allowed. Domain-level filtering is v2 hardening |
| Fixture listener (SF Stage B) | interface endpoints and S3 gateway only | Conforms |
| dbbootstrap (operations tooling) | interface endpoints and S3 gateway (443), RDS | **Conforms.** Narrowed on the owner's go, 2026-11-11 07:06Z (PR #106). The shared family's `verify` then passed in this group (task `b41ebdb0…`, exit 0, all four databases). |
| Backstage (prod VPC) | TCP 41620/42017/49964 to three proxy /32s (103.115.16.128, .145, .29); 443 to Entra (20.20.32.0/19, 20.190.128.0/18, 20.231.128.0/19, 40.126.0.0/18), Anthropic (160.79.104.0/23), the S3 prefix list and the interface endpoints; since 2026-11-21, 443 to the Bandersnatch admin endpoint's group `sg-014f253951cc91bb5` only (O-021; live read 2026-11-21: the baseline plus that one rule) | **§5 exception**: operational traffic only through its allowlisted proxies, never direct. This is the baseline allowlist, and every change to it is recorded here (DR-12). The admin endpoint rule is not source traffic (below) |

**Changes for the Bandersnatch admin interface (O-021, PR #118; applied 2026-11-21: staging, then the Backstage root, PR #125; the Backstage row above was read live afterwards).** Recorded per D-078 §5's fourth condition and §4's pinning clause, on Complex's review of 2026-11-16:
- **Backstage (prod VPC):** adds 443 to the security group of one interface endpoint in its own VPC. That endpoint reaches the Bandersnatch admin interface in staging through PrivateLink. The traffic stays inside AWS and never reaches an external target, so it is not source traffic. Backstage's other egress is unchanged.
- **Bandersnatch:** the existing 443 rule (O-019) also carries the admin interface's fetches of Microsoft Entra token-signing keys and metadata (`login.microsoftonline.com`; §2, an identity provider). It stays whenever the interface is on, whatever the mail mode. It is recorded under §4's pinning clause on the same grounds as Graph mail: the endpoints cannot be pinned by address, and the service carries no operational traffic.
- This is the first link from the prod VPC to a staging service. No platform rule forbids it, and Complex records it.

The staging VPC's default security group allows all egress but is attached to nothing (read 2026-11-11). D-078 §7 (`8a5d400`) scopes the rule to deployed environments: staging, and production when one exists. Developer machines are outside it.

## O-018: No ECS Exec for ShuttleForge

**Authority**: the owner's ruling, 2026-11-10 ("5. agree", on Overcast's recommendation, in answer to SF's plan item 22). | **Recorded**: 2026-11-10.

**The ruling:** ShuttleForge's task keeps holding no AWS credentials:
- no task role;
- `enableExecuteCommand` false;
- no cluster exec configuration;
- no `ssmmessages` endpoint.

**Instead,** any in-task verification SF needs is a **one-off task whose output lands in CloudWatch Logs**. It runs in SF's security group, with no secrets beyond what the check needs, and its revision is deregistered afterwards. Overcast's internal-TLS probe (`scripts/internal-tls-probe/`) is the pattern.

**Why.** Enabling Exec would give SF's task a role with `ssmmessages` permissions and open an interactive path into the task that holds live provider credentials. That reverses SF's security posture for a debugging convenience.

## O-019: Overcast hosts Bandersnatch, a gated delivery application

**Authority**: the owner, 2026-11-10 and 2026-11-11, in Overcast's session: "Yes, build it" (accepting the recommendations of [the spec](proposals/bandersnatch.md)), "Yes, apply it" (the image repository and push role), "hit it" (merging #90), and "Yes, do that" (this record's flag and CI arrangement). | **Recorded**: 2026-11-11.

**Platform record:** Complex **D-079** (`7dec384`, owner ruling 2026-11-11) registers Bandersnatch as the platform's external sharing path, a hosted application outside the module set, consistent with this entry.

Bandersnatch is a small application that serves a static page and a data download to one named outside recipient for one hour. Like Backstage (O-012) it is a **hosted application, not a module**: its code lives in its own private repository, and Overcast provides where it runs.

**What Overcast provides, on staging:**
- an image repository and a push role for the application's repository (applied 2026-11-11 02:05Z; trust corrected 02:10Z to that repository's immutable OIDC subject);
- behind `bandersnatch_enabled`: seven DynamoDB tables, a DynamoDB gateway endpoint, a private payload bucket, two secret shells, roles, a log group, a security group, an SNI certificate and one rule (priority 20) on the staging listener, and the service at desired count 0.

**Exception to O-017.** The service has outbound 443 to the internet, because its mail goes out through Microsoft 365 (owner's choice for the first share: no wait on Amazon SES production access). A security group cannot narrow this to Microsoft: the rule admits any HTTPS destination. It is one rule, `bsn_to_internet_443_graph`, present only in that mail mode. Moving to SES through a VPC endpoint removes it.

**The flag is on in committed code.** The tables have deletion protection and the bucket `prevent_destroy`, so a plan with the flag off fails rather than destroys. To keep every checkout and CI plan working, `bandersnatch_enabled` defaults to true. The private values (hostname, mail addresses, wording) stay out of this public repository: locally in the gitignored `terraform.tfvars`, in CI as repository secrets. A checkout without them fails at plan with a clear message.

**Not committed anywhere, by the owner's rule:** the recipient, the hostname, the mailbox, recipient-facing wording, release hashes.

## O-020: The public website moves to its own private repository, edited through Claude pull requests

**Authority**: the owner, 2026-11-16, in Overcast's session: "Accept, start spec", accepting decisions W1-W6 of [the website proposal](proposals/website-cms.md). | **Recorded**: 2026-11-16. Spec: [website.md](specs/website.md).

**The decisions:**
- **W1.** `arclightlabs.io` moves to a new private repository for the site alone (working name `arclightlabs-site`). The `gh-pages` branch here is frozen and tagged after cutover.
- **W2.** A co-owner (the editor) changes the site by asking Claude Code on the web; each change is a pull request with a preview. A form editor is added only if the pilot shows a need.
- **W3.** At launch, every change waits for the owner's approval. After 30 days or 10 merged changes, the owner decides whether content-only changes merge without review; structure stays owner-reviewed through `CODEOWNERS`.
- **W4.** Gated material for approved visitors goes through Bandersnatch (O-019, D-079), never the website.
- **W5.** Request Access becomes a Microsoft Forms form the editor owns, in place of the `mailto:` link.
- **W6.** Long video is embedded from YouTube in privacy-enhanced mode; only the hero loop stays in the repository.

**Ownership (D-058).** The site repository owns what runs: content, templates, styles and its own checks. Overcast owns where it runs: the Cloudflare project, preview access, the domains, cutover and rollback.

**Why.** The owner wants the site off their plate, with a review gate before anything goes live. The site today is one hand-written page in this public infrastructure repository (DR-6, DR-14), served at three public addresses (DR-5).

**Spec approved.** The owner approved [the spec](specs/website.md) on 2026-11-16 ("Approve with defaults"), taking its defaults for Q1-Q4:
- Q1: the hero keeps its current fonts, and reading pages use Jost.
- Q2: home-page navigation goes in the HUD's bottom bar, once there is something to link to.
- Q3: `www` and the apex both serve the site.
- Q4: a privacy notice is a standard page if wanted.

**Not yet done.** Nothing is built. Each later phase (build, pilot, cutover) waits for the owner's go; the repository, accounts, Cloudflare project and DNS changes are each the owner's to approve.

## O-021: Bandersnatch gets an admin interface that Backstage's Settings calls

**Authority**: the owner, 2026-11-16, in Overcast's Bandersnatch session. | **Recorded**: 2026-11-16, with the change (#118). Spec: [section 13 of the Bandersnatch proposal](proposals/bandersnatch.md). The interface's contract (schema 1.2) is in the application's repository.

**Request**, verbatim: "create a new setting page only available to platform owners/admins where we can register new people, see existing sessions, issue tokens, reissue tokens." Until now only the operator tool, run with administrator AWS credentials, could do this.

**The decisions:**
- **Placement.** The page lives inside Backstage, under Settings, behind Backstage's `admin` role ("in the actual backstage app, in settings - not as a separate thing hosted separately"). Both administrators are full Backstage administrators; there is no narrower role ("full role").
- **Shape.** Backstage calls an interface on Bandersnatch. Bandersnatch keeps its records, the code format and the invitation mail; Backstage never writes its tables ("Yes, option 1").
- **Releases.** The page also switches a release on and off ("yes, switch releases as well. Don't have an atomic unit for "releases" but we will get there eventually."). Off is an availability lever: nothing is deleted (A4 of the proposal).
- **Not a module.** Bandersnatch stays a hosted application (Complex D-079 §7, option b: "Yes, option b"). The running Backstage (O-012, the prototype) is not yet the architecture's Backstage module, so Complex records this interface as an exception in D-079. D-073 (Core JWT) and D-070 (no second admission gate) do not apply.
- **Path and identity** (Overcast's design, reviewed by Backstage and Complex). The path never leaves AWS: Backstage host → interface endpoint → PrivateLink → an internal NLB in staging → the task's port 8082, which serves only the interface. A first draft that went through Cloudflare was dropped, because it would have opened the Backstage host's egress to all of Cloudflare (D-078 §5). The caller authenticates with an Entra app-only token of `arclight-backstage` (one caller id, role `bandersnatch.admin`). Backstage names the acting administrator, and every change is audited under that name.

**Correction to O-019 / proposal §6.2.** The serving task could always create a token record (`UpdateItem` creates a missing item), so "cannot create a token" was never IAM-enforced. What this decision adds is reading the records, writing accounts and switching releases.

**Consequences.** About $24 a month while on (the NLB, one endpoint, a private zone). It is the platform's first link from the prod VPC to a staging service. The egress register (O-017) records the changes. It went live through the administrator steps in §13: the applications root, admin consent, two staging applies around one deploy, then the Backstage root. Each was applied on the owner's go and sequenced with Overcast's main session. **Live 2026-11-21:** steps 1-6 are done (receipt in PROJECT_STATE, item 4). Step 7, Backstage's Settings section, waits on Backstage's repository move.

**Settled with Complex, 2026-11-21:**
- The contract is held by Bandersnatch and Overcast, not registered in Complex; the owner confirmed this to Complex directly. The register-with-Complex rule stands for other contracts. Complex records the rulings (not a module, the contract held outside Complex, the network posture, the first prod→staging link) in a pointer under D-079 §7.
- The app-only trade is a design decision of the interface, owned by Overcast and Bandersnatch: whoever controls Backstage's server or its client secret can act as either administrator. Complex said it needs no owner sign-off. Bounds: the private path, one caller id, no delete anywhere, every change audited.

## O-022: Staging deploys are manual and wait for the owner's approval

**Authority**: the owner, 2026-11-23, in Overcast's main session ("Go", to removing the dispatch trigger and adding the reviewer). | **Recorded**: 2026-11-23, with the change. Supersedes O-009's `repository_dispatch` path.

**Why.** D-059 §8 forbids auto-deploy to staging while it carries operational material. Overcast found two gaps on 2026-11-21, while answering SF's Stage C question on no-auto-deploy:
- `deploy-service.yml` also accepted `repository_dispatch`. Any token with write access to this repository could deploy Core or ShuttleForge, with any existing tag. The last dispatch run was on 2026-07-10, and SF confirmed that its repository sends none.
- The `staging` GitHub environment had no protection rules.

SF's Stage C plan lists this fix as a precondition of its first live provider credential.

**The decisions:**
- `deploy-service.yml` is `workflow_dispatch` only.
- The `staging` environment requires the owner (`arclightintel-dev`) as reviewer. The `deploy` job waits for that approval, and so would `terraform-apply.yml` (disabled, DR-1).
  - Set 2026-11-23 15:55Z (rule `73684058`), read back.
  - "Prevent self-review" is off. Every session uses the owner's GitHub account, so with it on nobody could approve.
- **Sessions never approve a deployment**, through the UI or the API. Only the owner does.

**Limits.**
- The gate stops automation and makes each deploy an explicit, recorded approval. It cannot tell the owner from a session on the same account; the rule above covers that.
- `verify-image` has no environment. It assumes the deploy role through its `ref:refs/heads/main` trust before any approval, and only reads ECR.
- The environment has no branch policy, so a run from any branch reaches the approval step.
- Narrowing the trust and adding a branch policy are deferred to DR-1's deployment-model work (DR-26).
- ECS replacing a stopped task on the same digest-pinned revision is not a deploy, but it voids SF's leases (owner ruling 2026-11-23, relayed by SF).

## O-023: Backstage bootstraps on staging's ShuttleForge, admitted by Cryptkeeper tokens

**Authority**: the owner, 2026-12-16, in Overcast's main session: "we're going to go with the bootstrap with staging for expediency - we will need to migrate eventually"; "override shuttleforge". | **Recorded**: 2026-12-16, with the spec ([backstage-sf-bootstrap.md](proposals/backstage-sf-bootstrap.md)); nothing applied yet.

**Why.** Backstage's collectors need proxy leases. A ShuttleForge of Backstage's own would need a new task, a database and new secrets. The owner chose the running staging SF for speed and deferred the proper home (DR-28). Backstage will not use Core (owner, 2026-12-15), and Core is being retired. Backstage's Cryptkeeper, built on Core's token code, signs the lease-route token instead.

**The decisions:**
- The Backstage host reaches SF on 9000 and 9050 through PrivateLink. The service sits on SF's existing internal NLB; the endpoint is in the prod VPC and its group admits the host only. No tunnel, VPN or waypoint.
- Staging SF verifies lease-route tokens against Backstage's published key set (`shuttleforge_jwks_url`), not Core's.
  - Cryptkeeper signs with `iss` `https://core.internal` and `aud` `shuttleforge-api`, the values SF `5999bc0` requires. The issuer name is a deliberate misnomer for the bootstrap.
  - After the switch, staging SF accepts no Core token. Its other caller, Nerfherder, is at 0/0.
- For this SF, this supersedes D-070/D-073's "the Core scope grant is the only admission". It is an explicit, owner-granted exception to Overcast's standing practice of registering cross-service contracts with Complex: "There's no reason to involve complex. Core is going the way of the dodo" (owner, 2026-12-16, relayed by the Backstage lead).
- The bootstrap supersedes SF.11's Stage C gating (C-G6/C-G7) for the first live provider credential (owner, first-hand, "override shuttleforge"; Backstage D-117).
- Backstage authors the policy file (SF's code now lives in its repository). DR-16's mechanism is otherwise unchanged: Overcast writes it from the file's SHA-256 on the owner's go (`scripts/sf-policy-write.py`).

**Limits.**
- SF's trust runs through Cloudflare: whoever controls what Backstage's key-set URL returns can mint lease tokens. The owner accepted this for the bootstrap (2026-12-16, in Overcast's main session). Backstage's front door already trusts the same account. An S3-held key set read through staging's gateway endpoint is the hardening option.
- SF's key-set fetch depends on Backstage, Cloudflare and the prod ALB being up. Beyond 900 s without a refresh SF is `degraded`, and `deploy-service.yml` refuses SF deploys.
- SF revisions from before the switch carry Core's key-set URL, so they are no longer valid rollback targets.
- Through PrivateLink SF sees NLB addresses, so admission is the token and the lease credential only.
- Re-enabling Nerfherder on staging ends this arrangement or needs an SF that trusts more than one issuer.

## Core coordination disposition — not a new mechanism decision

**Review date**: 2026-10-01 | **Recorded here**: 2026-10-03.

The [7G/7F receipt](platform-interface/module-feedback/core-phase7-integration-response.md) records GO for the 7G source-contract acknowledgment, NO-GO for unattended scheduling and NO-GO for the reviewed 7F custody design. The historical [Phase 6A response](platform-interface/module-feedback/core-phase6a-sm-backend-response.md) is withdrawn as implementation guidance: startup execution-role access and version labels do not establish the promised runtime grant enforcement.

Core owns custody semantics and truthful completion/retry; Complex owns contract amendments; Overcast owns an agreed infrastructure realization; SF owns eventual B2 consumption. No resolver, STS/IAM mutation, duplication/deletion mechanism, new privilege or weaker staleness guarantee is selected. SF analysis remains deferred until B2, and 7F is separate from B1 and 7G. Source acknowledgment does not authorize migration, deployment or scheduling.
