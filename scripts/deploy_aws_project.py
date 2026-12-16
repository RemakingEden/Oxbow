"""Run one project's AWS deployment using values from the Compose .env file."""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parent.parent
TERRAFORM = ROOT / "infra" / "aws"
STATE_BOOTSTRAP = TERRAFORM / "state"
ENV_KEY = re.compile(r"^[A-Z][A-Z0-9_]*$")


class DeploymentError(Exception):
    pass


def parse_env(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    for number, source in enumerate(path.read_text().splitlines(), 1):
        line = source.strip()
        if not line or line.startswith("#"):
            continue
        if "=" not in line:
            raise DeploymentError(f"Invalid .env assignment at line {number}")
        key, value = line.split("=", 1)
        key = key.strip()
        if not ENV_KEY.fullmatch(key) or key in values:
            raise DeploymentError(f"Invalid or repeated .env key at line {number}")
        value = value.strip()
        if value.startswith(('"', "'")):
            if len(value) < 2 or value[-1] != value[0]:
                raise DeploymentError(f"Unclosed .env quote at line {number}")
            value = value[1:-1]
        values[key] = value
    return values


def settings(values: dict[str, str], account: str, revision: str) -> dict[str, str]:
    def required(key: str) -> str:
        value = values.get(key, "")
        if not value:
            raise DeploymentError(f"Set {key} in .env")
        return value

    slug = values.get("AWS_PROJECT_SLUG") or required("COMPOSE_PROJECT_NAME")
    region = required("AWS_REGION")
    domain = required("PROJECT_DOMAIN")
    secret = required("ADMIN_SECRET")
    email = required("BUDGET_EMAIL")
    if not re.fullmatch(r"[a-z][a-z0-9-]{1,25}[a-z0-9]", slug):
        raise DeploymentError("AWS_PROJECT_SLUG must use 3-27 lowercase letters, digits or hyphens and end in a letter or digit")
    if not re.fullmatch(r"[a-z]{2}(?:-gov)?-[a-z]+-[0-9]+", region):
        raise DeploymentError("AWS_REGION is invalid")
    if not re.fullmatch(r"[a-z0-9-]+(?:\.[a-z0-9-]+){2,}", domain):
        raise DeploymentError("PROJECT_DOMAIN must be a lowercase subdomain")
    if not re.fullmatch(r"[a-fA-F0-9]{64}", secret):
        raise DeploymentError("ADMIN_SECRET must be 64 hexadecimal characters")
    if not re.fullmatch(r"[^@]+@[^@]+\.[^@]+", email):
        raise DeploymentError("BUDGET_EMAIL is invalid")
    if not re.fullmatch(r"[0-9]{12}", account):
        raise DeploymentError("AWS account identity is invalid")
    if not re.fullmatch(r"[a-f0-9]{7,40}", revision):
        raise DeploymentError("Git revision is invalid")
    def bool_value(key: str, default: str) -> str:
        value = values.get(key, default)
        if value not in ("true", "false"):
            raise DeploymentError(f"{key} must be true or false")
        return value
    def int_value(key: str, default: str, minimum: int, maximum: int) -> str:
        value = values.get(key, default)
        if not re.fullmatch(r"0|[1-9][0-9]*", value) or not minimum <= int(value) <= maximum:
            raise DeploymentError(f"{key} must be between {minimum} and {maximum}")
        return value

    repo = f"{account}.dkr.ecr.{region}.amazonaws.com/arta-{slug}"
    options = {
        "project_slug": slug,
        "aws_region": region,
        "project_domain": domain,
        "image_uri": f"{repo}:{revision}",
        "worker_image_uri": f"{repo}:{revision}-worker",
        "migration_image_uri": f"{repo}:{revision}-migration",
        "active_db_name": values.get("AWS_ACTIVE_DB_NAME", "arta"),
        "monthly_budget_usd": int_value("MONTHLY_BUDGET_USD", "30", 5, 10000),
        "budget_email": email,
        "max_instances": int_value("AWS_MAX_INSTANCES", "2", 1, 10),
        "max_acu": values.get("AWS_MAX_ACU", "2"),
        "project_name": required("PROJECT_NAME"),
        "map_tile_url": values.get("MAP_TILE_URL", "https://tile.openstreetmap.org/{z}/{x}/{y}.png"),
        "map_attribution": values.get("MAP_ATTRIBUTION", "© OpenStreetMap contributors"),
        "allow_visitor_spot_creation": bool_value("ALLOW_VISITOR_SPOT_CREATION", "false"),
        "project_daily_upload_count": int_value("PROJECT_DAILY_UPLOAD_COUNT", "0", 0, 1000000),
        "project_daily_upload_bytes": int_value("PROJECT_DAILY_UPLOAD_BYTES", "0", 0, 1000000000000),
        "spot_daily_upload_count": int_value("SPOT_DAILY_UPLOAD_COUNT", "0", 0, 1000000),
        "spot_daily_upload_bytes": int_value("SPOT_DAILY_UPLOAD_BYTES", "0", 0, 1000000000000),
        "spot_min_publication_interval_seconds": int_value("SPOT_MIN_PUBLICATION_INTERVAL_SECONDS", "3600", 0, 604800),
        "spot_removal_days": int_value("SPOT_REMOVAL_DAYS", "30", 1, 3650),
        "upload_image_compression": bool_value("UPLOAD_IMAGE_COMPRESSION", "true"),
        "upload_image_max_edge": int_value("UPLOAD_IMAGE_MAX_EDGE", "2560", 320, 4096),
        "upload_image_quality": int_value("UPLOAD_IMAGE_QUALITY", "85", 40, 95),
        "upload_image_max_bytes": int_value("UPLOAD_IMAGE_MAX_BYTES", "8388608", 1, 26214400),
        "stabilisation_enabled": bool_value("STABILISATION_ENABLED", "false"),
        "stabilisation_methods": values.get("STABILISATION_METHODS", "sift_similarity,ecc_rigid,sift_perspective"),
        "stabilisation_default": values.get("STABILISATION_DEFAULT", "original"),
        "stabilisation_only_default": bool_value("STABILISATION_ONLY_DEFAULT", "false"),
        "enable_ip_rate_limit": bool_value("AWS_ENABLE_IP_RATE_LIMIT", "true"),
        "ip_requests_per_5_minutes": int_value("AWS_IP_REQUESTS_PER_5_MINUTES", "1000", 100, 100000),
        "admin_secret": secret,
        "admin_secret_version": int_value("ADMIN_SECRET_VERSION", "1", 1, 1000000),
    }
    try:
        acu = float(options["max_acu"])
    except ValueError as error:
        raise DeploymentError("AWS_MAX_ACU must be 1-16 in half-ACU steps") from error
    if not 1 <= acu <= 16 or acu * 2 != int(acu * 2):
        raise DeploymentError("AWS_MAX_ACU must be 1-16 in half-ACU steps")
    methods = options["stabilisation_methods"].split(",")
    allowed = {"sift_similarity", "ecc_rigid", "sift_perspective"}
    if not methods or any(method not in allowed for method in methods) or len(set(methods)) != len(methods):
        raise DeploymentError("STABILISATION_METHODS must list distinct supported methods")
    if options["stabilisation_default"] != "original" and (
        options["stabilisation_enabled"] != "true" or options["stabilisation_default"] not in methods
    ):
        raise DeploymentError("STABILISATION_DEFAULT must be original or an enabled method")
    if options["stabilisation_only_default"] == "true" and (
        options["stabilisation_enabled"] != "true" or options["stabilisation_default"] == "original"
    ):
        raise DeploymentError("STABILISATION_ONLY_DEFAULT requires an enabled aligned default method")
    if not re.fullmatch(r"[a-z][a-z0-9_]{2,62}", options["active_db_name"]):
        raise DeploymentError("AWS_ACTIVE_DB_NAME must be a safe PostgreSQL database name")
    if values.get("ROUTE53_ZONE_ID"):
        options["route53_zone_id"] = values["ROUTE53_ZONE_ID"]
    return options


def call(args: list[str], *, cwd: Path = ROOT, env: dict[str, str] | None = None,
         input_text: str | None = None, capture: bool = False) -> str:
    result = subprocess.run(args, cwd=cwd, env=env, input=input_text, text=True,
                            stdout=subprocess.PIPE if capture else None,
                            stderr=subprocess.PIPE if capture else None, check=False)
    if result.returncode:
        raise DeploymentError(f"Command failed: {args[0]} {args[1] if len(args) > 1 else ''}")
    return result.stdout or ""


def aws_identity() -> str:
    try:
        return json.loads(call(["aws", "sts", "get-caller-identity", "--output", "json"], capture=True))["Account"]
    except (KeyError, ValueError) as error:
        raise DeploymentError("Could not read AWS account identity") from error


def state_bucket(account: str, region: str) -> str:
    return f"arta-tfstate-{account}-{region}"


def remote_init(bucket: str, region: str, slug: str, account: str) -> None:
    call(["terraform", "init", "-input=false", "-reconfigure",
          f"-backend-config=bucket={bucket}", f"-backend-config=key=projects/{slug}/terraform.tfstate",
          f"-backend-config=region={region}", "-backend-config=encrypt=true",
          "-backend-config=use_lockfile=true", f"-backend-config=allowed_account_ids=[\"{account}\"]"], cwd=TERRAFORM)


def prepare_preview_configuration(destination: Path) -> None:
    """Preview the checked-in resources before the remote state bucket exists."""
    original_backend = 'backend "s3" {}'
    for source in TERRAFORM.glob("*.tf"):
        target = destination / source.name
        if source.name == "versions.tf":
            configuration = source.read_text()
            if configuration.count(original_backend) != 1:
                raise DeploymentError("Expected one S3 backend in versions.tf")
            target.write_text(configuration.replace(original_backend, 'backend "local" {}'))
        else:
            shutil.copy2(source, target)
    shutil.copy2(TERRAFORM / ".terraform.lock.hcl", destination / ".terraform.lock.hcl")


def bucket_exists(bucket: str, account: str) -> bool:
    response = subprocess.run(["aws", "s3api", "head-bucket", "--bucket", bucket,
                               "--expected-bucket-owner", account],
                              stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
                              text=True, check=False)
    if response.returncode == 0:
        return True
    if "404" in response.stderr or "Not Found" in response.stderr:
        return False
    raise DeploymentError("State bucket cannot be verified as owned by this AWS account")


def verify_bucket(bucket: str, account: str) -> None:
    if not bucket_exists(bucket, account):
        raise DeploymentError("Terraform state bucket is missing")
    try:
        encryption = json.loads(call(["aws", "s3api", "get-bucket-encryption", "--bucket", bucket,
                                      "--expected-bucket-owner", account], capture=True))
        versioning = json.loads(call(["aws", "s3api", "get-bucket-versioning", "--bucket", bucket,
                                      "--expected-bucket-owner", account], capture=True))
        access = json.loads(call(["aws", "s3api", "get-public-access-block", "--bucket", bucket,
                                  "--expected-bucket-owner", account], capture=True))
    except (ValueError, KeyError) as error:
        raise DeploymentError("Could not verify Terraform state bucket protection") from error
    algorithm = encryption.get("ServerSideEncryptionConfiguration", {}).get("Rules", [{}])[0].get("ApplyServerSideEncryptionByDefault", {}).get("SSEAlgorithm")
    blocks = access.get("PublicAccessBlockConfiguration", {})
    if algorithm not in ("AES256", "aws:kms") or versioning.get("Status") != "Enabled" or not all(
        blocks.get(key) is True for key in ("BlockPublicAcls", "IgnorePublicAcls", "BlockPublicPolicy", "RestrictPublicBuckets")
    ):
        raise DeploymentError("Terraform state bucket must have encryption, versioning, and all public access blocks")


def ensure_bucket(bucket: str, region: str, account: str) -> None:
    if bucket_exists(bucket, account):
        verify_bucket(bucket, account)
        return
    call(["terraform", "init", "-input=false"], cwd=STATE_BOOTSTRAP)
    call(["terraform", "apply", "-input=false", "-auto-approve",
          f"-var=aws_region={region}"], cwd=STATE_BOOTSTRAP)
    verify_bucket(bucket, account)


def build_image(image_uri: str, dockerfile: str) -> None:
    context = ROOT if dockerfile == "Migration.Dockerfile" else ROOT / "backend"
    platform = "linux/arm64" if dockerfile == "Migration.Dockerfile" else "linux/amd64"
    call(["docker", "buildx", "build", "--platform", platform, "--load",
          "-f", str(ROOT / "backend" / dockerfile), "-t", image_uri, str(context)])
    call(["docker", "push", image_uri])


def image_exists(region: str, slug: str, tag: str) -> bool:
    return subprocess.run(
        ["aws", "ecr", "describe-images", "--region", region,
         "--repository-name", f"arta-{slug}", "--image-ids", f"imageTag={tag}"],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False,
    ).returncode == 0


def run(command: str, env_file: Path) -> None:
    values = parse_env(env_file)
    account = aws_identity()
    revision = call(["git", "rev-parse", "--short=12", "HEAD"], capture=True).strip()
    options = settings(values, account, revision)
    region, slug = options["aws_region"], options["project_slug"]
    bucket = state_bucket(account, region)
    runtime = {**os.environ, **{f"TF_VAR_{key}": value for key, value in options.items()}}
    runtime["AWS_REGION"] = region
    found = bucket_exists(bucket, account)
    if command == "apply":
        if call(["git", "status", "--porcelain"], capture=True).strip():
            raise DeploymentError("Commit the project before building an immutable AWS image")
        ensure_bucket(bucket, region, account)
        remote_init(bucket, region, slug, account)
        call(["terraform", "apply", "-input=false", "-auto-approve", "-target=aws_ecr_repository.api", "-target=aws_acm_certificate.project"], cwd=TERRAFORM, env=runtime)
        if not options.get("route53_zone_id") and certificate_status(runtime, region) != "ISSUED":
            print("DNS checkpoint 1 of 2: create this certificate validation CNAME at your DNS provider.")
            print(call(["terraform", "output", "-json", "validation_records"], cwd=TERRAFORM, env=runtime, capture=True))
            print("This is an expected pause, not a failed deployment. Keep the record for renewal; run apply again after the certificate is issued.")
            return
        missing_api = not image_exists(region, slug, revision)
        missing_worker = options["stabilisation_enabled"] == "true" and not image_exists(region, slug, f"{revision}-worker")
        missing_migration = not image_exists(region, slug, f"{revision}-migration")
        if missing_api or missing_worker or missing_migration:
            password = call(["aws", "ecr", "get-login-password", "--region", region], capture=True)
            registry = f"{account}.dkr.ecr.{region}.amazonaws.com"
            call(["docker", "login", "--username", "AWS", "--password-stdin", registry], input_text=password)
            if missing_api:
                build_image(options["image_uri"], "Dockerfile")
            if missing_worker:
                build_image(options["worker_image_uri"], "Worker.Dockerfile")
            if missing_migration:
                build_image(options["migration_image_uri"], "Migration.Dockerfile")
        call(["terraform", "apply", "-input=false", "-auto-approve"], cwd=TERRAFORM, env=runtime)
        if not options.get("route53_zone_id"):
            print("DNS checkpoint 2 of 2: ensure this project CNAME exists at your DNS provider:")
            print(call(["terraform", "output", "-json", "target_record"], cwd=TERRAFORM, env=runtime, capture=True))
            print("Keep both CNAME records. The project is ready to join after its HTTPS endpoint responds.")
    else:
        if found:
            verify_bucket(bucket, account)
            remote_init(bucket, region, slug, account)
            if command == "plan":
                call(["terraform", "plan", "-input=false"], cwd=TERRAFORM, env=runtime)
        elif command != "plan":
            raise DeploymentError("No AWS deployment state exists; run plan then apply")
        else:
            call(["terraform", "init", "-input=false"], cwd=STATE_BOOTSTRAP)
            call(["terraform", "plan", "-input=false", f"-var=aws_region={region}"], cwd=STATE_BOOTSTRAP)
            with tempfile.TemporaryDirectory(prefix="arta-aws-plan-") as temporary_directory:
                preview = Path(temporary_directory)
                prepare_preview_configuration(preview)
                call(["terraform", "init", "-input=false"], cwd=preview)
                call(["terraform", "plan", "-input=false"], cwd=preview, env=runtime)
        if command == "status":
            outputs = json.loads(call(["terraform", "output", "-json"], cwd=TERRAFORM, env=runtime, capture=True))
            print(json.dumps({"outputs": outputs, "live_certificate_status": certificate_status(runtime, region)}, indent=2))
        elif command == "dns-records":
            records = json.loads(call(["terraform", "output", "-json", "validation_records"], cwd=TERRAFORM, env=runtime, capture=True))
            try:
                records.append(json.loads(call(["terraform", "output", "-json", "target_record"], cwd=TERRAFORM, env=runtime, capture=True)))
            except DeploymentError:
                pass
            print(json.dumps(records, indent=2))


def certificate_status(runtime: dict[str, str], region: str) -> str:
    arn = call(["terraform", "output", "-raw", "certificate_arn"], cwd=TERRAFORM, env=runtime, capture=True).strip()
    return call(["aws", "acm", "describe-certificate", "--region", region,
                 "--certificate-arn", arn, "--query", "Certificate.Status", "--output", "text"], capture=True).strip()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("plan", "apply", "status", "dns-records"))
    parser.add_argument("--env-file", type=Path, default=ROOT / ".env")
    args = parser.parse_args()
    try:
        run(args.command, args.env_file)
    except (DeploymentError, FileNotFoundError) as error:
        print(f"AWS deployment: {error}", file=sys.stderr)
        raise SystemExit(1) from None
