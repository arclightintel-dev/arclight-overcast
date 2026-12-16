"""Create Backstage's keys-vault key once, straight into Secrets Manager (O-023 prerequisite).

The keys vault (PODBAY_KEYS_KEY_FILE) reads exactly 32 random bytes. This script generates them,
writes their base64 to arclight/backstage/<env>/keys-vault-key and prints only the VersionId. The
value is never printed, logged or written to disk here.

It REFUSES if the secret already has a value: replacing the key would make every secret sealed
with the old one unreadable. There is no rotate or overwrite mode by design.

Check (default): shows whether a value exists.
    py -3.13 scripts/backstage-vault-key.py
Create (on the owner's go, before the host that renders it is started):
    py -3.13 scripts/backstage-vault-key.py --create

Afterwards the owner keeps one offline copy of the value (AWS console, Secrets Manager, Retrieve
secret value), since losing it loses the sealed secrets.
"""

import argparse
import base64
import secrets
import sys

import boto3


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--environment", default="prod")
    parser.add_argument("--region", default="us-east-1")
    parser.add_argument("--create", action="store_true")
    args = parser.parse_args()

    secret_id = f"arclight/backstage/{args.environment}/keys-vault-key"
    client = boto3.client("secretsmanager", region_name=args.region)
    stages = client.describe_secret(SecretId=secret_id).get("VersionIdsToStages", {})
    print(f"{secret_id}: {'HAS A VERSION' if stages else 'empty shell'} ({len(stages)} version(s))")

    if not args.create:
        return 0
    if stages:
        print("REFUSED: the secret already has a version; a second key would orphan every sealed secret")
        return 1

    # A fixed request token makes the first write the only one: a concurrent second run with a
    # different value fails (ResourceExistsException) instead of replacing it.
    value = base64.b64encode(secrets.token_bytes(32)).decode("ascii")
    result = client.put_secret_value(
        SecretId=secret_id, SecretString=value, ClientRequestToken="backstage-keys-vault-key-initial-000001"
    )
    del value
    print(f"created: VersionId {result['VersionId']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
