# Project backup and restore

These commands support the repository's API and stabilisation-worker Docker Compose deployment with PostgreSQL16. Run them from the project checkout on a host with Docker Compose 2.26.0 or newer and normal POSIX shell utilities. Compose 2.25.0 has a `config --format json` regression that makes the backup preflight fail before stopping services. Node and PostgreSQL clients run in containers; no host Node install is required.

## Create a backup

Use the same environment file and Compose overrides as the deployed project. Select the project explicitly so the command cannot infer the wrong deployment:

```sh
export COMPOSE_PROJECT_NAME=meadow
export PROJECT_ENV_FILE=config/.env
./scripts/backup-project /srv/backups/meadow-2026-11-03
```

The destination must be new, and its parent directory must already exist. Create the backup parent on the intended storage before running the command; the tool flushes that directory as part of sealing. The command builds the maintenance image, stops the running worker and API gracefully, dumps PostgreSQL, copies/verifies the entire photo directory and resumes only the services that were running. Before publishing COMPLETE it flushes the dump, manifest, photo files and containing backup directories. A service that was already stopped remains stopped. PostgreSQL is left running. Normal Compose startup does not start maintenance services.

Downtime includes the database dump, full photo copy and verification; duration grows with dataset size and storage speed. Allow space for a complete additional copy. Do not change database/photo files, deployment configuration or containers concurrently. Multiple API or worker replicas and other writers are unsupported during this operation.

The private directory contains database.dump, photos/, manifest.json and, only after success, COMPLETE. The manifest records every payload's byte length/SHA-256, project identity/public configuration (including stabilisation settings), migration versions and a semantic digest of project rows including receipt timestamps. COMPLETE hashes the manifest. Neither an existing backup nor source originals are overwritten. Staging and untracked regular photo files and empty directories are retained; symlinks/special files are refused. A corrupt original, derived PNG or an unrecoverable pending photo fails verification instead of producing a misleading complete backup.

Copy completed backups to independent storage and protect access. The directory contains complete photographs and capture metadata; it is not encrypted. Choose encryption and backup frequency appropriate to your project. Keep the private environment file/administrator secret in a separate secret backup: environment secrets and PostgreSQL role passwords are not included here. Recovery reaches the snapshot recorded in the latest completed backup. Its manifest creation time is recorded while writes are paused; uploads accepted after service resumes, including before the completion seal is printed, require a later backup. A host `config/` folder alone is not an independent backup.

## Restore into a fresh project

Use a separate project name and a new `config/` folder with empty `db/` and
`images/` directories. Put a new environment file in that folder and set
`OXBOW_CONFIG_DIR` to its path (relative to the checkout or absolute). Supply
the same public project name,
visitor-creation policy, map and stabilisation settings recorded in
manifest.json. Keep the original administrator secret for transparent admin
reconnection, or rotate it intentionally and tell administrators to re-enter
it. PostgreSQL password and host port may differ.

```sh
export COMPOSE_PROJECT_NAME=meadow-restored
export PROJECT_ENV_FILE=projects/meadow-restored/config/.env
./scripts/restore-project /srv/backups/meadow-2026-11-03
```

Use a backup from a trusted source. PostgreSQL restore executes commands from the archive; checksums detect accidental alteration but do not authenticate its author. Keep the backup immutable during restore.

The command refuses any existing target API container, even stopped, and requires an empty target database and photo directory, including relations in schemas outside the search path. It validates the sealed read-only bundle, starts only PostgreSQL, rechecks emptiness and imports in one transaction. It checks the restored identity/semantic digest, copies photos with application ownership and worker-readable directories, verifies referenced bytes, then starts the API and worker. Normal startup may reconcile preserved pending observations. No force flag, drop or data deletion is provided.

Installation identity comes from the dump. Returning the restored deployment to its original public URL permits existing phones to continue using that identity; DNS/reverse-proxy routing is an operator action. A new URL still follows the app's explicit connection-update flow. There is no automatic redirection of queued uploads.

For Compose overrides, export the normal COMPOSE_FILE list before either command, for example `COMPOSE_FILE=compose.yaml:compose.production.yaml`. Relative environment/Compose paths are resolved from the repository. Backup paths are resolved from the invoking directory; paths containing a colon are rejected to avoid ambiguous Docker bind syntax. Use one checkout/host and Docker context for this deployment's maintenance. The tool checks the fully resolved Compose configuration before pausing/importing. Apply photo mounts, database/environment settings and network overrides consistently to api, stabilisation-worker, backup and restore; API-only overrides are refused. Nested photo mounts and external/custom PostgreSQL services are outside this command contract.

## Interrupted or refused operations

A handled backup failure/signal attempts to restore the API and worker's prior states and leaves payload files for diagnosis without COMPLETE. If resuming fails, the command exits unsuccessfully and reports it. Inspect the API/database/storage, then recover service before another backup. Never treat a retained partial directory as a completed backup.

A failed restore keeps its API stopped and retains imported/copied target data. Retrying into that nonempty target is refused. Preserve it for diagnosis and choose another fresh project, or investigate explicitly; these commands never erase it for you. The source deployment and backup remain unchanged.

The per-project lock is `.local/maintenance/<project>.lock`, with an owner file naming PID/action/project. After a hard kill or host failure, inspect that owner, confirm no maintenance containers/processes are still active and inspect API state before removing the explained stale lock. Resume previously running source services with `docker compose --project-name "$COMPOSE_PROJECT_NAME" --env-file "$PROJECT_ENV_FILE" start api stabilisation-worker` and check readiness. Do not remove an unexplained lock or assume a killed command completed.

For planned API downtime and large datasets, inform field teams beforehand; their already-cached data and local upload queue remain on their phones. Requests interrupted before acknowledgement retry with their existing IDs. Do not use `docker compose down -v` to upgrade or recover a deployment whose data you need.

## Compatibility and limits

Bundle format2 supports PostgreSQL16 and the schema versions in the matching checkout. Format1 bundles require the matching older checkout before considering upgrades. Restore a format2 bundle with matching stabilisation settings, then change them after the restored project is healthy if needed. Bundle metadata is bounded to64MiB/250,000 file and directory entries, relative paths to4096characters and tree depth64. Every file must be regular; references/pending candidates must satisfy the existing JPEG size/checksum contract. There is no automatic retention, stale-lock deletion or cleanup of failed backups/restore data.

The implementation uses PostgreSQL's documented [custom-format dump](https://www.postgresql.org/docs/16/app-pgdump.html) and [transactional restore/error behavior](https://www.postgresql.org/docs/16/app-pgrestore.html). The read-only bundle is verified before importing; only successfully verified targets are activated.
