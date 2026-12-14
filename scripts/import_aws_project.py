#!/usr/bin/env python3
"""Validate and import a sealed Compose backup into an inactive AWS database."""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from scripts.aws_migration_bundle import BundleError, validate_bundle
from scripts.deploy_aws_project import (DeploymentError, TERRAFORM, ROOT, aws_identity,
                                        parse_env, remote_init, settings, state_bucket, verify_bucket)


DATABASE_NAME = re.compile(r"[a-z][a-z0-9_]{2,62}\Z")


def command(arguments: list[str], *, environment: dict[str, str] | None = None) -> str:
    result = subprocess.run(arguments, env=environment, text=True, capture_output=True, check=False)
    if result.returncode:
        raise DeploymentError(f"{arguments[0]} failed: {result.stderr.strip()[:500]}")
    return result.stdout


def terraform_output(name: str, environment: dict[str, str]) -> object:
    return json.loads(command(["terraform", "-chdir=" + str(TERRAFORM), "output", "-json", name],
                              environment=environment))


def wait_for_task(cluster: str, task: str, region: str) -> None:
    deadline = time.monotonic() + 7200
    while time.monotonic() < deadline:
        response = json.loads(command(["aws", "ecs", "describe-tasks", "--cluster", cluster,
                                       "--tasks", task, "--region", region, "--output", "json"]))
        tasks = response.get("tasks", [])
        if len(tasks) != 1 or response.get("failures"):
            raise DeploymentError("Migration task cannot be described")
        current = tasks[0]
        if current.get("lastStatus") == "STOPPED":
            containers = current.get("containers", [])
            if len(containers) != 1 or containers[0].get("exitCode") != 0:
                raise DeploymentError(f"Migration task failed: {current.get('stoppedReason', 'see ECS logs')}")
            return
        time.sleep(15)
    raise DeploymentError("Migration task did not finish within two hours; inspect ECS before retrying")


def run(action: str, bundle_directory: Path, database: str, env_file: Path) -> None:
    bundle = validate_bundle(bundle_directory)
    if not DATABASE_NAME.fullmatch(database) or database == "arta":
        raise DeploymentError("Choose a fresh database name separate from arta")
    values = parse_env(env_file)
    if action == "plan":
        options = settings(values, "000000000000", "0000000")
    else:
        account = aws_identity()
        revision = command(["git", "rev-parse", "--short=12", "HEAD"]).strip()
        options = settings(values, account, revision)
    active = options["active_db_name"]
    if database == active:
        raise DeploymentError("Import database must differ from the active database")
    print(json.dumps({"action": action, "project": options["project_slug"], "database": database,
                      "installationId": bundle.installation_id, "sourceSchema": bundle.schema_version,
                      "counts": bundle.counts, "files": len(bundle.files)}, indent=2))
    if action == "plan":
        return
    region = options["aws_region"]
    slug = options["project_slug"]
    verify_bucket(state_bucket(account, region), account)
    remote_init(state_bucket(account, region), region, slug, account)
    environment = {**os.environ, **{f"TF_VAR_{key}": value for key, value in options.items()}}
    bucket = terraform_output("bucket_name", environment)
    cluster = terraform_output("ecs_cluster_arn", environment)
    definition = terraform_output("migration_task_definition_arn", environment)
    subnets = terraform_output("migration_subnets", environment)
    group = terraform_output("migration_security_group", environment)
    deployed_database = terraform_output("active_database_name", environment)
    if not isinstance(bucket, str) or not isinstance(cluster, str) or not isinstance(definition, str):
        raise DeploymentError("Migration Terraform outputs are missing")
    if database == deployed_database:
        raise DeploymentError("Import database is currently active in AWS")
    prefix = f"migration-staging/{uuid.uuid4()}/"
    # The validated directory is immutable for this command. The task verifies it again after upload.
    command(["aws", "s3", "sync", str(bundle.root), f"s3://{bucket}/{prefix}",
             "--region", region, "--no-progress", "--no-follow-symlinks"])
    print(f"Staged bundle: s3://{bucket}/{prefix}", flush=True)
    overrides = {"containerOverrides": [{"name": "migration", "environment": [
        {"name": "MIGRATION_PREFIX", "value": prefix},
        {"name": "MIGRATION_DATABASE_NAME", "value": database}]}]}
    network = {"awsvpcConfiguration": {"subnets": subnets, "securityGroups": [group],
                                        "assignPublicIp": "ENABLED"}}
    response = json.loads(command(["aws", "ecs", "run-task", "--cluster", cluster,
                                   "--task-definition", definition, "--launch-type", "FARGATE",
                                   "--network-configuration", json.dumps(network),
                                   "--overrides", json.dumps(overrides),
                                   "--region", region, "--output", "json"]))
    if response.get("failures") or len(response.get("tasks", [])) != 1:
        raise DeploymentError("ECS refused the migration task")
    task = response["tasks"][0]["taskArn"]
    print(f"Import task started: {task}", flush=True)
    wait_for_task(cluster, task, region)
    with tempfile.TemporaryDirectory() as temporary:
        receipt_path = Path(temporary) / "receipt.json"
        command(["aws", "s3api", "get-object", "--bucket", bucket,
                 "--key", prefix + "receipt.json", "--region", region, str(receipt_path)])
        receipt = json.loads(receipt_path.read_text())
    if (receipt.get("database") != database or receipt.get("installationId") != bundle.installation_id
            or receipt.get("manifestSha256") != bundle.manifest_checksum
            or receipt.get("counts") != bundle.counts):
        raise DeploymentError("Migration receipt does not match the local backup")
    print(json.dumps({"task": task, "receipt": receipt, "stagingPrefix": prefix}, indent=2))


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
        print(f"AWS import: {error}", file=sys.stderr)
        raise SystemExit(1) from None


if __name__ == "__main__":
    main()
