"""Import a sealed project backup into an inactive database on an AWS micro instance."""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile
import time
import uuid

from scripts.aws_migration_bundle import BundleError, validate_bundle
from scripts.deploy_aws_project import DeploymentError, aws_identity, call, parse_env, state_bucket
from scripts.deploy_aws_micro_project import (
    ROOT,
    docker_login,
    image_exists,
    settings,
    terraform_init,
    terraform_output,
)


DATABASE_NAME = re.compile(r"[a-z][a-z0-9_]{2,62}\Z")


def command(arguments: list[str], *, environment: dict[str, str] | None = None) -> str:
    result = subprocess.run(arguments, env=environment, text=True, capture_output=True, check=False)
    if result.returncode:
        raise DeploymentError(f"{arguments[0]} failed: {result.stderr.strip()[:500]}")
    return result.stdout


def migration_image(region: str, repository: str, revision: str, account: str) -> str:
    registry = f"{account}.dkr.ecr.{region}.amazonaws.com"
    tag = f"{revision}-arm64-migration"
    uri = f"{registry}/{repository}:{tag}"
    if not image_exists(region, repository, tag):
        docker_login(region, registry)
        call(["docker", "buildx", "build", "--platform", "linux/arm64", "--load",
              "-f", str(ROOT / "backend" / "Migration.Dockerfile"), "-t", uri, str(ROOT)])
        call(["docker", "push", uri])
    return uri


def run_import_on_instance(instance_id: str, region: str, slug: str, bucket: str,
                           prefix: str, database: str, image_uri: str) -> None:
    # The SSM payload contains identifiers only. The instance reads its own root-only
    # database password file; neither the password nor admin secret travels through SSM.
    script = f"""set -euo pipefail
source /etc/arta/{slug}-db.env
test -n "$POSTGRES_PASSWORD"
docker container inspect {slug}-db >/dev/null
if docker exec {slug}-db psql -U rewilding -d postgres -Atqc \
  "SELECT 1 FROM pg_database WHERE datname='{database}'" | grep -q 1; then
  echo 'Import database already exists; choose a fresh name' >&2
  exit 1
fi
umask 077
credentials_file=$(mktemp /etc/arta/{slug}-import.XXXXXX)
trap 'rm -f "$credentials_file"' EXIT
printf 'DATABASE_CREDENTIALS={{"username":"rewilding","password":"%s"}}\\n' \
  "$POSTGRES_PASSWORD" > "$credentials_file"
aws ecr get-login-password --region {region} | docker login --username AWS \
  --password-stdin {shlex.quote(image_uri.split('/')[0])} >/dev/null
docker pull --platform linux/arm64 {shlex.quote(image_uri)} >/dev/null
docker run --rm --network {slug} --env-file "$credentials_file" \
  -e MIGRATION_BUCKET={shlex.quote(bucket)} \
  -e MIGRATION_PREFIX={shlex.quote(prefix)} \
  -e MIGRATION_DATABASE_NAME={shlex.quote(database)} \
  -e DB_HOST={slug}-db -e MIGRATION_DB_SSL_MODE=disable \
  {shlex.quote(image_uri)}
"""
    with tempfile.NamedTemporaryFile(mode="w", suffix=".json") as parameters:
        json.dump({"commands": [script], "executionTimeout": ["7200"]}, parameters)
        parameters.flush()
        response = json.loads(command([
            "aws", "ssm", "send-command", "--region", region,
            "--document-name", "AWS-RunShellScript", "--instance-ids", instance_id,
            "--parameters", f"file://{parameters.name}", "--output", "json",
        ]))
    command_id = response["Command"]["CommandId"]
    deadline = time.monotonic() + 7300
    while time.monotonic() < deadline:
        try:
            invocation = json.loads(command([
                "aws", "ssm", "get-command-invocation", "--region", region,
                "--command-id", command_id, "--instance-id", instance_id,
                "--output", "json",
            ]))
        except DeploymentError:
            time.sleep(5)
            continue
        status = invocation["Status"]
        if status == "Success":
            print(invocation["StandardOutputContent"].strip())
            return
        if status in ("Failed", "Cancelled", "TimedOut", "Cancelling"):
            print(invocation["StandardErrorContent"].strip(), file=sys.stderr)
            raise DeploymentError("Micro project import failed; inspect the inactive database")
        time.sleep(15)
    raise DeploymentError("Micro project import timed out; inspect SSM before retrying")


def run(action: str, bundle_directory: Path, database: str, env_file: Path) -> None:
    bundle = validate_bundle(bundle_directory)
    if not DATABASE_NAME.fullmatch(database) or database == "arta":
        raise DeploymentError("Choose a fresh database name separate from arta")
    values = parse_env(env_file)
    if action == "plan":
        terraform, runtime = settings(values, "000000000000", "0000000")
    else:
        if command(["git", "status", "--porcelain"]).strip():
            raise DeploymentError("Commit the project before building an immutable migration image")
        account = aws_identity()
        revision = command(["git", "rev-parse", "--short=12", "HEAD"]).strip()
        terraform, runtime = settings(values, account, revision)
    if database == runtime["ACTIVE_DB_NAME"]:
        raise DeploymentError("Import database must differ from the configured active database")
    print(json.dumps({"action": action, "project": terraform["project_slug"], "database": database,
                      "installationId": bundle.installation_id, "sourceSchema": bundle.schema_version,
                      "counts": bundle.counts, "files": len(bundle.files)}, indent=2), flush=True)
    if action == "plan":
        return
    region = runtime["AWS_REGION"]
    bucket = state_bucket(account, region)
    terraform_init(bucket, region, account, runtime["STATE_KEY"])
    environment = {**os.environ, **{f"TF_VAR_{key}": value for key, value in terraform.items()}}
    photo_bucket = terraform_output("photo_bucket_name", environment)
    instance_id = terraform_output("instance_id", environment)
    repository = terraform_output("ecr_repository_name", environment)
    prefix = f"migration-staging/{uuid.uuid4()}/"
    command(["aws", "s3", "sync", str(bundle.root), f"s3://{photo_bucket}/{prefix}",
             "--region", region, "--no-progress", "--no-follow-symlinks"])
    print(f"Staged bundle: s3://{photo_bucket}/{prefix}", flush=True)
    image_uri = migration_image(region, repository, revision, account)
    run_import_on_instance(instance_id, region, terraform["project_slug"], photo_bucket,
                           prefix, database, image_uri)
    with tempfile.TemporaryDirectory() as temporary:
        receipt_path = Path(temporary) / "receipt.json"
        command(["aws", "s3api", "get-object", "--bucket", photo_bucket,
                 "--key", prefix + "receipt.json", "--region", region, str(receipt_path)])
        receipt = json.loads(receipt_path.read_text())
    expected_schema = 9 if bundle.schema_version == 7 else bundle.schema_version
    if (receipt.get("database") != database or receipt.get("installationId") != bundle.installation_id
            or receipt.get("manifestSha256") != bundle.manifest_checksum
            or receipt.get("schemaVersion") != expected_schema
            or receipt.get("counts") != bundle.counts
            or receipt.get("photoFiles") != sum(item.path.startswith("photos/") for item in bundle.files)):
        raise DeploymentError("Micro import receipt does not match the sealed backup")
    print(json.dumps({"receipt": receipt, "stagingPrefix": prefix}, indent=2))
    print("Import is inactive. Set AWS_ACTIVE_DB_NAME and AWS_MICRO_EXPECTED_INSTALLATION_ID",
          "to the receipt values, review the plan, then deploy to activate.")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("plan", "run"))
    parser.add_argument("bundle_directory", type=Path)
    parser.add_argument("database_name")
    parser.add_argument("--env-file", type=Path, default=ROOT / ".env")
    arguments = parser.parse_args()
    try:
        run(arguments.action, arguments.bundle_directory, arguments.database_name, arguments.env_file)
    except (DeploymentError, BundleError, OSError, ValueError, KeyError) as error:
        print(f"AWS micro import: {error}", file=sys.stderr)
        raise SystemExit(1) from None


if __name__ == "__main__":
    main()
