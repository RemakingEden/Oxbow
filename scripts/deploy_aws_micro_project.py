"""Deploy a small ARM64 project backend onto one EC2 instance."""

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

from scripts.deploy_aws_project import (
    DeploymentError,
    aws_identity,
    bucket_exists,
    call,
    ensure_bucket,
    parse_env,
    state_bucket,
)


ROOT = Path(__file__).resolve().parent.parent
TERRAFORM = ROOT / "infra" / "aws-micro"
DEPLOY_SCRIPT = TERRAFORM / "deploy.sh"


def settings(values: dict[str, str], account: str, revision: str) -> tuple[dict[str, str], dict[str, str]]:
    def required(key: str) -> str:
        value = values.get(key, "")
        if not value:
            raise DeploymentError(f"Set {key} in .env")
        return value

    def boolean(key: str, default: str) -> str:
        value = values.get(key, default)
        if value not in ("true", "false"):
            raise DeploymentError(f"{key} must be true or false")
        return value

    def integer(key: str, default: str, minimum: int, maximum: int) -> str:
        value = values.get(key, default)
        if not re.fullmatch(r"0|[1-9][0-9]*", value) or not minimum <= int(value) <= maximum:
            raise DeploymentError(f"{key} must be between {minimum} and {maximum}")
        return value

    slug = values.get("AWS_PROJECT_SLUG") or required("COMPOSE_PROJECT_NAME")
    region = required("AWS_REGION")
    domain = required("PROJECT_DOMAIN")
    secret = required("ADMIN_SECRET")
    if not re.fullmatch(r"[a-z][a-z0-9-]{1,25}[a-z0-9]", slug):
        raise DeploymentError("AWS_PROJECT_SLUG must use 3-27 lowercase letters, digits or hyphens")
    if not re.fullmatch(r"[a-z]{2}-(?:gov-)?[a-z]+-[0-9]+", region):
        raise DeploymentError("AWS_REGION is invalid")
    if not re.fullmatch(r"[a-z0-9-]+(?:\.[a-z0-9-]+){2,}", domain):
        raise DeploymentError("PROJECT_DOMAIN must be a lowercase subdomain")
    if not re.fullmatch(r"[a-fA-F0-9]{64}", secret):
        raise DeploymentError("ADMIN_SECRET must be 64 hexadecimal characters")
    if not re.fullmatch(r"[0-9]{12}", account):
        raise DeploymentError("AWS account identity is invalid")
    if not re.fullmatch(r"[a-f0-9]{7,40}", revision):
        raise DeploymentError("Git revision is invalid")

    existing = {
        "existing_vpc_id": values.get("AWS_MICRO_EXISTING_VPC_ID", ""),
        "existing_public_subnet_id": values.get("AWS_MICRO_EXISTING_PUBLIC_SUBNET_ID", ""),
        "existing_photo_bucket_name": values.get("AWS_MICRO_EXISTING_PHOTO_BUCKET_NAME", ""),
        "existing_admin_secret_name": values.get("AWS_MICRO_EXISTING_ADMIN_SECRET_NAME", ""),
        "existing_ecr_repository_name": values.get("AWS_MICRO_EXISTING_ECR_REPOSITORY_NAME", ""),
        "backup_bucket_name": values.get("AWS_MICRO_BACKUP_BUCKET_NAME", ""),
    }
    if bool(existing["existing_vpc_id"]) != bool(existing["existing_public_subnet_id"]):
        raise DeploymentError("Set both AWS_MICRO_EXISTING_VPC_ID and AWS_MICRO_EXISTING_PUBLIC_SUBNET_ID")
    state_key = values.get("AWS_MICRO_STATE_KEY", f"projects/{slug}/micro/terraform.tfstate")
    if not re.fullmatch(r"[a-zA-Z0-9/_-]+\.tfstate", state_key) or ".." in state_key:
        raise DeploymentError("AWS_MICRO_STATE_KEY is invalid")
    terraform = {
        "project_slug": slug,
        "aws_region": region,
        "project_domain": domain,
        "admin_secret": secret,
        "admin_secret_version": integer("ADMIN_SECRET_VERSION", "1", 1, 1000000),
        "instance_type": values.get("AWS_MICRO_INSTANCE_TYPE", "t4g.micro"),
        "root_volume_gib": integer("AWS_MICRO_ROOT_VOLUME_GIB", "30", 20, 100),
    }
    if terraform["instance_type"] not in ("t4g.micro", "t4g.small", "t4g.medium"):
        raise DeploymentError("AWS_MICRO_INSTANCE_TYPE must be t4g.micro, t4g.small, or t4g.medium")
    terraform.update({key: value for key, value in existing.items() if value})
    for name, key in (
        ("route53_zone_id", "ROUTE53_ZONE_ID"),
        ("purpose_tag", "AWS_MICRO_PURPOSE_TAG"),
        ("security_group_description", "AWS_MICRO_SECURITY_GROUP_DESCRIPTION"),
    ):
        if values.get(key):
            terraform[name] = values[key]

    runtime = {
        "PROJECT_SLUG": slug,
        "AWS_REGION": region,
        "PROJECT_DOMAIN": domain,
        "ACTIVE_DB_NAME": values.get("AWS_ACTIVE_DB_NAME", "arta"),
        "EXPECTED_INSTALLATION_ID": values.get("AWS_MICRO_EXPECTED_INSTALLATION_ID", ""),
        "PROJECT_NAME": required("PROJECT_NAME"),
        "MAP_TILE_URL": values.get("MAP_TILE_URL", "https://tile.openstreetmap.org/{z}/{x}/{y}.png"),
        "MAP_ATTRIBUTION": values.get("MAP_ATTRIBUTION", "© OpenStreetMap contributors"),
        "ALLOW_VISITOR_SPOT_CREATION": boolean("ALLOW_VISITOR_SPOT_CREATION", "false"),
        "STABILISATION_ENABLED": boolean("STABILISATION_ENABLED", "false"),
        "STABILISATION_METHODS": values.get("STABILISATION_METHODS", "sift_similarity,ecc_rigid,sift_perspective"),
        "STABILISATION_DEFAULT": values.get("STABILISATION_DEFAULT", "original"),
        "STABILISATION_ONLY_DEFAULT": boolean("STABILISATION_ONLY_DEFAULT", "false"),
        "PROJECT_DAILY_UPLOAD_COUNT": integer("PROJECT_DAILY_UPLOAD_COUNT", "0", 0, 1000000),
        "PROJECT_DAILY_UPLOAD_BYTES": integer("PROJECT_DAILY_UPLOAD_BYTES", "0", 0, 1000000000000),
        "SPOT_DAILY_UPLOAD_COUNT": integer("SPOT_DAILY_UPLOAD_COUNT", "0", 0, 1000000),
        "SPOT_DAILY_UPLOAD_BYTES": integer("SPOT_DAILY_UPLOAD_BYTES", "0", 0, 1000000000000),
        "SPOT_MIN_PUBLICATION_INTERVAL_SECONDS": integer("SPOT_MIN_PUBLICATION_INTERVAL_SECONDS", "3600", 0, 604800),
        "SPOT_REMOVAL_DAYS": integer("SPOT_REMOVAL_DAYS", "30", 1, 3650),
        "UPLOAD_IMAGE_COMPRESSION": boolean("UPLOAD_IMAGE_COMPRESSION", "true"),
        "UPLOAD_IMAGE_MAX_EDGE": integer("UPLOAD_IMAGE_MAX_EDGE", "2560", 320, 4096),
        "UPLOAD_IMAGE_QUALITY": integer("UPLOAD_IMAGE_QUALITY", "85", 40, 95),
        "UPLOAD_IMAGE_MAX_BYTES": integer("UPLOAD_IMAGE_MAX_BYTES", "8388608", 1, 26214400),
    }
    if not re.fullmatch(r"[a-z][a-z0-9_]{2,62}", runtime["ACTIVE_DB_NAME"]):
        raise DeploymentError("AWS_ACTIVE_DB_NAME must be a safe PostgreSQL database name")
    if runtime["EXPECTED_INSTALLATION_ID"] and not re.fullmatch(
        r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}",
        runtime["EXPECTED_INSTALLATION_ID"],
    ):
        raise DeploymentError("AWS_MICRO_EXPECTED_INSTALLATION_ID must be a UUID")
    methods = runtime["STABILISATION_METHODS"].split(",")
    allowed = {"sift_similarity", "ecc_rigid", "sift_perspective"}
    if any(method not in allowed for method in methods) or len(methods) != len(set(methods)):
        raise DeploymentError("STABILISATION_METHODS must list distinct supported methods")
    if runtime["STABILISATION_DEFAULT"] != "original" and (
        runtime["STABILISATION_ENABLED"] != "true" or runtime["STABILISATION_DEFAULT"] not in methods
    ):
        raise DeploymentError("STABILISATION_DEFAULT must be original or an enabled method")
    if runtime["STABILISATION_ONLY_DEFAULT"] == "true" and (
        runtime["STABILISATION_ENABLED"] != "true" or runtime["STABILISATION_DEFAULT"] == "original"
    ):
        raise DeploymentError("STABILISATION_ONLY_DEFAULT requires an enabled aligned default method")
    runtime["STATE_KEY"] = state_key
    return terraform, runtime


def terraform_init(bucket: str, region: str, account: str, state_key: str) -> None:
    call([
        "terraform", "init", "-input=false", "-reconfigure",
        f"-backend-config=bucket={bucket}",
        f"-backend-config=key={state_key}",
        f"-backend-config=region={region}",
        "-backend-config=encrypt=true",
        "-backend-config=use_lockfile=true",
        f'-backend-config=allowed_account_ids=["{account}"]',
    ], cwd=TERRAFORM)


def terraform_output(name: str, environment: dict[str, str]) -> str:
    return call(["terraform", "output", "-raw", name], cwd=TERRAFORM, env=environment, capture=True).strip()


def image_exists(region: str, repository: str, tag: str) -> bool:
    return subprocess.run([
        "aws", "ecr", "describe-images", "--region", region,
        "--repository-name", repository, "--image-ids", f"imageTag={tag}",
    ], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False).returncode == 0


def docker_login(region: str, registry: str) -> None:
    password = call(["aws", "ecr", "get-login-password", "--region", region], capture=True)
    call(["docker", "login", "--username", "AWS", "--password-stdin", registry], input_text=password)


def build_image(region: str, repository: str, tag: str, dockerfile: str, registry: str) -> str:
    uri = f"{registry}/{repository}:{tag}"
    if not image_exists(region, repository, tag):
        call(["docker", "buildx", "build", "--platform", "linux/arm64", "--load",
              "-f", str(ROOT / "backend" / dockerfile), "-t", uri, str(ROOT / "backend")])
        call(["docker", "push", uri])
    return uri


def deploy_to_instance(instance_id: str, runtime: dict[str, str]) -> None:
    commands = "\n".join(f"export {key}={shlex.quote(value)}" for key, value in runtime.items() if key != "STATE_KEY")
    commands += "\n" + DEPLOY_SCRIPT.read_text()
    with tempfile.NamedTemporaryFile(mode="w", suffix=".json") as parameters:
        json.dump({"commands": [commands]}, parameters)
        parameters.flush()
        for attempt in range(20):
            try:
                response = json.loads(call([
                    "aws", "ssm", "send-command", "--region", runtime["AWS_REGION"],
                    "--document-name", "AWS-RunShellScript", "--instance-ids", instance_id,
                    "--parameters", f"file://{parameters.name}", "--output", "json",
                ], capture=True))
                break
            except DeploymentError:
                if attempt == 19:
                    raise DeploymentError("Instance did not become available in Systems Manager") from None
                time.sleep(15)
    command_id = response["Command"]["CommandId"]
    for _ in range(120):
        try:
            invocation = json.loads(call([
                "aws", "ssm", "get-command-invocation", "--region", runtime["AWS_REGION"],
                "--command-id", command_id, "--instance-id", instance_id,
                "--output", "json",
            ], capture=True))
        except DeploymentError:
            time.sleep(5)
            continue
        if invocation["Status"] == "Success":
            print(invocation["StandardOutputContent"].strip())
            return
        if invocation["Status"] in {"Failed", "Cancelled", "TimedOut", "Cancelling"}:
            print(invocation["StandardOutputContent"].strip(), file=sys.stderr)
            print(invocation["StandardErrorContent"].strip(), file=sys.stderr)
            raise DeploymentError("Instance deployment failed")
        time.sleep(5)
    raise DeploymentError("Instance deployment did not finish within ten minutes")


def run(command: str, env_file: Path) -> None:
    values = parse_env(env_file)
    account = aws_identity()
    revision = call(["git", "rev-parse", "--short=12", "HEAD"], capture=True).strip()
    terraform, runtime = settings(values, account, revision)
    region = runtime["AWS_REGION"]
    bucket = state_bucket(account, region)
    environment = {**os.environ, **{f"TF_VAR_{key}": value for key, value in terraform.items()}}
    environment["AWS_REGION"] = region
    if command == "apply":
        if call(["git", "status", "--porcelain"], capture=True).strip():
            raise DeploymentError("Commit the project before building immutable AWS images")
        ensure_bucket(bucket, region, account)
    elif not bucket_exists(bucket, account):
        raise DeploymentError("State bucket is missing; bootstrap infra/aws/state before planning")
    terraform_init(bucket, region, account, runtime["STATE_KEY"])
    if command == "plan":
        call(["terraform", "plan", "-input=false"], cwd=TERRAFORM, env=environment)
        return
    if command == "status":
        print("Instance:", terraform_output("instance_id", environment))
        print("Public IP:", terraform_output("public_ip", environment))
        print("URL:", f"https://{runtime['PROJECT_DOMAIN']}")
        return
    call(["terraform", "apply", "-input=false", "-auto-approve"], cwd=TERRAFORM, env=environment)
    repository = terraform_output("ecr_repository_name", environment)
    registry = f"{account}.dkr.ecr.{region}.amazonaws.com"
    docker_login(region, registry)
    runtime["API_IMAGE_URI"] = build_image(region, repository, f"{revision}-arm64-api", "Dockerfile", registry)
    runtime["WORKER_IMAGE_URI"] = (
        build_image(region, repository, f"{revision}-arm64-worker", "Worker.Dockerfile", registry)
        if runtime["STABILISATION_ENABLED"] == "true" else ""
    )
    runtime["PHOTO_BUCKET_NAME"] = terraform_output("photo_bucket_name", environment)
    runtime["ADMIN_SECRET_NAME"] = terraform_output("admin_secret_name", environment)
    runtime["BACKUP_BUCKET_NAME"] = terraform_output("backup_bucket_name", environment)
    deploy_to_instance(terraform_output("instance_id", environment), runtime)
    print("Point the DNS A record at", terraform_output("public_ip", environment))
    print("Check", f"https://{runtime['PROJECT_DOMAIN']}/api/v1/project")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("plan", "apply", "status"))
    parser.add_argument("--env-file", type=Path, default=ROOT / ".env")
    arguments = parser.parse_args()
    try:
        run(arguments.command, arguments.env_file)
    except (DeploymentError, OSError, KeyError, ValueError) as error:
        parser.exit(1, f"{error}\n")
