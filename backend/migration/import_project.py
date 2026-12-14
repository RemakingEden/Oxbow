"""One-off ECS import of a sealed project backup into a fresh Aurora database."""

from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

from aws_migration_bundle import (BundleError, MAX_ENTRIES, MAX_MANIFEST_BYTES,
                                  validate_bundle, _safe_path)


DATABASE_NAME = re.compile(r"[a-z][a-z0-9_]{2,62}\Z")
S3_PREFIX = re.compile(r"migration-staging/[a-f0-9-]{36}/\Z")
MIGRATIONS = Path(__file__).resolve().parent / "migrations"
if not MIGRATIONS.is_dir():
    MIGRATIONS = Path(__file__).resolve().parent.parent / "migrations"


class ImportError(Exception):
    """Import failed without activating the destination database."""


def run_command(arguments: list[str], *, environment: dict[str, str] | None = None,
                capture: bool = False) -> str:
    result = subprocess.run(arguments, env=environment, text=True, check=False,
                            stdout=subprocess.PIPE if capture else None,
                            stderr=subprocess.PIPE if capture else None)
    if result.returncode:
        detail = result.stderr.strip() if capture and result.stderr else ""
        raise ImportError(f"{arguments[0]} failed: {detail[:500]}")
    return result.stdout or ""


def database_environment(credentials: str, host: str, ssl_mode: str = "require") -> dict[str, str]:
    try:
        parsed = json.loads(credentials)
        username = parsed["username"]
        password = parsed["password"]
    except (ValueError, KeyError, TypeError) as error:
        raise ImportError("Invalid database credentials") from error
    if not isinstance(username, str) or not isinstance(password, str) or not username or not password:
        raise ImportError("Invalid database credentials")
    if ssl_mode not in ("require", "disable"):
        raise ImportError("Invalid database SSL mode")
    return {**os.environ, "PGHOST": host, "PGUSER": username, "PGPASSWORD": password,
            "PGSSLMODE": ssl_mode, "PGCONNECT_TIMEOUT": "30"}


def database_query(database: str, sql: str, environment: dict[str, str]) -> object:
    output = run_command(["psql", "-X", "-A", "-t", "-v", "ON_ERROR_STOP=1",
                          "-d", database, "-c", sql], environment=environment, capture=True)
    try:
        return json.loads(output.strip())
    except ValueError as error:
        raise ImportError("Could not read restored database facts") from error


def restore_database(bundle, name: str, environment: dict[str, str]) -> None:
    # createdb refuses an existing name, including a previous partial import.
    run_command(["createdb", "--maintenance-db=postgres", name], environment=environment, capture=True)
    run_command(["pg_restore", "--exit-on-error", "--single-transaction", "--no-owner",
                 "--no-privileges", "-d", name, str(bundle.root / "database.dump")],
                environment=environment, capture=True)
    if bundle.schema_version == 7:
        with tempfile.NamedTemporaryFile(mode="w", suffix=".sql", delete=False) as script:
            path = Path(script.name)
            script.write("BEGIN;\n")
            for version in (8, 9):
                migration = next(MIGRATIONS.glob(f"{version:03d}_*.sql"))
                script.write(migration.read_text() + "\n")
                script.write(f"INSERT INTO schema_migrations (version) VALUES ({version});\n")
            script.write("COMMIT;\n")
        try:
            run_command(["psql", "-X", "-v", "ON_ERROR_STOP=1", "-d", name, "-f", str(path)],
                        environment=environment, capture=True)
        finally:
            path.unlink()


def database_facts(name: str, environment: dict[str, str]) -> dict:
    facts = database_query(name, """SELECT json_build_object(
      'installationId', (SELECT id FROM installation),
      'versions', (SELECT json_agg(version ORDER BY version) FROM schema_migrations),
      'baselines', (SELECT count(*) FROM spot_baselines),
      'observations', (SELECT count(*) FROM observations),
      'pending', (SELECT count(*) FROM observations WHERE state = 'pending'),
      'reviewStages', (SELECT count(*) FROM review_stages),
      'originals', (SELECT coalesce(json_agg(json_build_object(
        'path', 'originals/' || observation_id || '.jpg',
        'checksum', metadata->'image'->>'checksum',
        'length', (metadata->'image'->>'length')::integer)
        ORDER BY observation_id), '[]'::json) FROM observations),
      'derived', (SELECT coalesce(json_agg(json_build_object(
        'path', output_path, 'checksum', output_checksum, 'length', output_length)
        ORDER BY work_id), '[]'::json) FROM stabilisation_work WHERE status = 'succeeded')
    )""", environment)
    if not isinstance(facts, dict):
        raise ImportError("Invalid restored database facts")
    return facts


def verify_facts(bundle, facts: dict) -> list:
    expected_counts = bundle.counts
    restored_schema_version = 9 if bundle.schema_version == 7 else bundle.schema_version
    if (facts.get("installationId") != bundle.installation_id
            or facts.get("versions") != list(range(1, restored_schema_version + 1))
            or any(facts.get(key) != expected_counts[key] for key in ("baselines", "observations", "pending"))
            or facts.get("reviewStages") != 0):
        raise ImportError("Restored database identity, schema or counts differ from backup")
    photo_files = {item.path.removeprefix("photos/"): item for item in bundle.files
                   if item.path.startswith("photos/")}
    originals = facts.get("originals")
    derived = facts.get("derived")
    if not isinstance(originals, list) or not isinstance(derived, list):
        raise ImportError("Invalid restored photo records")
    for record in originals + derived:
        if not isinstance(record, dict):
            raise ImportError("Invalid restored photo record")
        item = photo_files.get(record.get("path"))
        if item is None or item.checksum != record.get("checksum") or item.length != record.get("length"):
            raise ImportError("Restored photo record differs from backup")
    if len(originals) != expected_counts["observations"]:
        raise ImportError("Restored original count differs from backup")
    return list(photo_files.values())


def put_photo(bucket: str, item, root: Path) -> None:
    key = item.path.removeprefix("photos/")
    source = root / item.path
    result = subprocess.run(["aws", "s3api", "put-object", "--bucket", bucket,
                             "--key", key, "--body", str(source), "--if-none-match", "*",
                             "--checksum-algorithm", "SHA256"],
                            text=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, check=False)
    if result.returncode == 0:
        return
    # An existing key is safe only if its complete bytes match. Avoid relying on S3 ETags.
    with tempfile.TemporaryDirectory() as temporary:
        existing = Path(temporary) / "object"
        try:
            run_command(["aws", "s3api", "get-object", "--bucket", bucket, "--key", key,
                         str(existing)], capture=True)
        except ImportError as error:
            raise ImportError(f"Could not create or verify S3 photo key {key}") from error
        digest = hashlib.sha256()
        with existing.open("rb") as photo:
            for block in iter(lambda: photo.read(1024 * 1024), b""):
                digest.update(block)
        if existing.stat().st_size != item.length or digest.hexdigest() != item.checksum:
            raise ImportError(f"S3 photo key conflicts with backup: {key}")


def import_project(bucket: str, prefix: str, name: str, host: str, credentials: str,
                   ssl_mode: str = "require") -> dict:
    if not DATABASE_NAME.fullmatch(name) or name == "arta":
        raise ImportError("Choose a fresh database name, separate from arta")
    if not S3_PREFIX.fullmatch(prefix) or not bucket or not host:
        raise ImportError("Invalid import target")
    environment = database_environment(credentials, host, ssl_mode)
    with tempfile.TemporaryDirectory(prefix="arta-import-") as temporary:
        root = Path(temporary)
        run_command(["aws", "s3", "sync", f"s3://{bucket}/{prefix}", str(root), "--no-progress"])
        # S3 has no empty directories. Recreate only sealed manifest directories;
        # validate_bundle checks that the final tree is exactly what was sealed.
        manifest_path = root / "manifest.json"
        if manifest_path.stat().st_size > MAX_MANIFEST_BYTES:
            raise ImportError("Staged backup manifest exceeds limits")
        raw_manifest = manifest_path.read_bytes()
        expected_seal = hashlib.sha256(raw_manifest).hexdigest().encode() + b"\n"
        seal_path = root / "COMPLETE"
        if seal_path.stat().st_size != len(expected_seal) or seal_path.read_bytes() != expected_seal:
            raise ImportError("Staged backup seal does not match")
        manifest = json.loads(raw_manifest)
        if (not isinstance(manifest, dict) or not isinstance(manifest.get("directories"), list)
                or len(manifest["directories"]) > MAX_ENTRIES):
            raise ImportError("Invalid staged backup inventory")
        for directory in manifest["directories"]:
            if not _safe_path(directory) or not (directory == "photos" or directory.startswith("photos/")):
                raise ImportError("Unsafe staged backup directory")
            (root / directory).mkdir(parents=True, exist_ok=True)
        bundle = validate_bundle(root)
        restore_database(bundle, name, environment)
        facts = database_facts(name, environment)
        photos = verify_facts(bundle, facts)
        for item in photos:
            put_photo(bucket, item, root)
        receipt = {"database": name, "installationId": bundle.installation_id,
                   "manifestSha256": bundle.manifest_checksum,
                   "schemaVersion": 9 if bundle.schema_version == 7 else bundle.schema_version,
                   "counts": bundle.counts, "photoFiles": len(photos),
                   "projectConfig": bundle.project_config}
        receipt_file = root / "receipt.json"
        receipt_file.write_text(json.dumps(receipt, indent=2) + "\n")
        run_command(["aws", "s3api", "put-object", "--bucket", bucket,
                     "--key", prefix + "receipt.json", "--body", str(receipt_file),
                     "--if-none-match", "*"], capture=True)
        return receipt


def main() -> None:
    try:
        receipt = import_project(os.environ["MIGRATION_BUCKET"], os.environ["MIGRATION_PREFIX"],
                                 os.environ["MIGRATION_DATABASE_NAME"], os.environ["DB_HOST"],
                                 os.environ["DATABASE_CREDENTIALS"],
                                 os.environ.get("MIGRATION_DB_SSL_MODE", "require"))
        print(json.dumps({"database": receipt["database"], "photoFiles": receipt["photoFiles"]}))
    except (ImportError, BundleError, KeyError, OSError, StopIteration, ValueError, TypeError) as error:
        print(f"Migration failed: {error}", file=sys.stderr)
        raise SystemExit(1) from None


if __name__ == "__main__":
    main()
