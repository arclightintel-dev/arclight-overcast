"""Write a reviewed ShuttleForge policy file into its secret shell (DR-16, O-023).

The file's author hands over its exact bytes (repository, commit, path) and the SHA-256 of the raw
YAML. This script refuses any file whose hash differs, then writes base64(YAML) as one line to
arclight/<env>/shuttleforge/policy-yaml-b64. It never prints the policy: only the hash, the size,
the secret's versions and, after a write, the new VersionId for the receipt.

Dry run (default): checks the hash and shows the secret's current versions.
    py -3.13 scripts/sf-policy-write.py --file policy.yaml --sha256 <hex>
Write (on the owner's go for this change):
    py -3.13 scripts/sf-policy-write.py --file policy.yaml --sha256 <hex> --write

Binding is separate: shuttleforge_policy_enabled = true in the staging root (first time only),
then an SF deploy. Every deploy voids leases.
"""

import argparse
import base64
import hashlib
import sys
from pathlib import Path

import boto3


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--file", required=True, type=Path)
    parser.add_argument("--sha256", required=True)
    parser.add_argument("--environment", default="staging")
    parser.add_argument("--region", default="us-east-1")
    parser.add_argument("--write", action="store_true")
    args = parser.parse_args()

    data = args.file.read_bytes()
    digest = hashlib.sha256(data).hexdigest()
    if digest != args.sha256.strip().lower():
        print(f"REFUSED: sha256 {digest} does not match the handed-over {args.sha256}")
        return 1
    if not data.strip():
        print("REFUSED: the file is empty")
        return 1
    print(f"file ok: sha256 {digest}, {len(data)} bytes")

    secret_id = f"arclight/{args.environment}/shuttleforge/policy-yaml-b64"
    client = boto3.client("secretsmanager", region_name=args.region)
    versions = client.describe_secret(SecretId=secret_id).get("VersionIdsToStages", {})
    print(f"{secret_id}: {len(versions)} version(s) {sorted(sum(versions.values(), []))}")

    if not args.write:
        print("dry run: nothing written (add --write on the owner's go)")
        return 0

    encoded = base64.b64encode(data).decode("ascii")
    result = client.put_secret_value(SecretId=secret_id, SecretString=encoded)
    print(f"written: VersionId {result['VersionId']} (sha256 {digest})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
