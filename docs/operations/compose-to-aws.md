# Move a Compose project to AWS

Use the source project's existing `backup-project` command to create a sealed private snapshot. The AWS import starts from that completed backup directory; it does not contact or change the source deployment. A backup pauses the source API and worker while PostgreSQL and photo files are copied, then resumes them. Keep the source checkout at its deployed version when taking the backup. The source host needs Docker Compose 2.26.0 or newer for the preflight's JSON configuration check; 2.25.0 prints YAML despite `--format json`.

The importer accepts a format-2 bundle from PostgreSQL 16 with migrations 1–7, 1–9, or 1–11, no pending observations, and no review stages. It verifies `COMPLETE`, the exact file inventory, and every payload's SHA-256 before staging anything to AWS. Keep the bundle private: it contains photographs and database metadata, and its checksum seal is not a signature.

The import uses a **new** database in the existing Aurora cluster. The current AWS API and worker keep using their old database until `AWS_ACTIVE_DB_NAME` is deliberately changed in the project's `.env` and the normal Terraform deployment is applied. A failed import leaves its database and staged data for inspection; retry with a new database name. Rehearsals must use an isolated backup and database. A final live cutover requires a fresh backup after source writes have stopped, followed by verification and a project address update on phones when the URL changes.

## Before starting

Deploy the AWS project with `scripts/deploy-aws-project apply` from a committed branch containing this importer. Keep `AWS_ACTIVE_DB_NAME` unset (the default is `arta`) until the import has been checked. The deployment creates a one-off ECS migration task; it does not run it. Use a private backup location with space for the PostgreSQL archive and photo files. The AWS account used by the import command needs access to the project Terraform state, S3 photo bucket, and ECS `RunTask`/`DescribeTasks` plus permission to pass the two task roles.

On the **source host**, use its deployed checkout and `config/.env`. Older
volume-backed checkouts may use a root `.env`; set `PROJECT_ENV_FILE` to the
file that deployment actually uses.

```sh
COMPOSE_PROJECT_NAME=your-compose-project PROJECT_ENV_FILE=config/.env \
  scripts/backup-project /private/backups/project-snapshot
```

The backup command briefly stops and restarts the source API and worker. Confirm `COMPLETE` exists, then transfer the entire directory privately to the operator machine. Keep a separate durable copy; AWS staging expires after seven days. Do not run another source backup while copying this snapshot.

## Validate and import

Run from the repository root on the operator machine, using the `.env` for the **AWS target project**. The destination name must be a new PostgreSQL database name with lowercase letters, digits or underscores; never use `arta` or an active database.

```sh
scripts/import-aws-project plan /private/backups/project-snapshot project_import_20261208
scripts/import-aws-project run /private/backups/project-snapshot project_import_20261208
```

`plan` checks the local seal, exact inventory, and every payload checksum without contacting AWS. Format-2 manifests do not record review-stage counts, so `plan` cannot check those rows. `run` stages the verified bundle in the project's private S3 bucket, starts the Terraform-defined ECS task, waits for it, and checks its receipt against the local manifest. The task creates a new database, restores it, applies migrations 8 and 9 to schema-7 backups, checks installation identity, row counts, photo references and bytes, and copies originals and derived images to their original S3 keys. The normal API startup applies any remaining migrations after activation. It rejects review stages before publishing photos or a receipt. Existing objects are only accepted when their SHA-256 and length match. The task writes `receipt.json` only after all checks succeed. The CLI prints its S3 staging prefix, task ARN and receipt. Review the receipt's project name and settings against the AWS `.env`, especially alignment methods and upload limits.

An interrupted or failed import may leave a partial **inactive** database and some photo objects. Do not rerun with that database name. Inspect the ECS migration log and choose a fresh name for another attempt. The active database remains available. The importer never drops a database or deletes existing photo bytes.

## Activate and roll back

For a rehearsal, stop after checking the receipt and current project endpoint. For final cutover, first let pending uploads complete on every phone and pause new captures until the address change is finished. The app stores upload intents against both the installation ID and address, so an intent for the old address will not automatically follow an address update. Stop the source API and worker **before** taking a fresh sealed backup so no new writes can arrive between the snapshot and cutover:

```sh
docker compose --project-name your-compose-project --env-file config/.env stop --timeout 150 stabilisation-worker api
COMPOSE_PROJECT_NAME=your-compose-project PROJECT_ENV_FILE=config/.env \
  scripts/backup-project /private/backups/final-snapshot
```

Run those commands from the source checkout. When the services were already stopped, `backup-project` leaves them stopped. Import the final snapshot into another new database, check the receipt and public project settings, then set `AWS_ACTIVE_DB_NAME` in the AWS project's private `.env` to that exact database name. Run the normal `scripts/deploy-aws-project plan` and inspect that the API and worker task definitions change to the selected database without replacing Aurora or the photo bucket. Then run `scripts/deploy-aws-project apply` and check the HTTPS project endpoint, spot count, photo display, alignment results and a test upload before directing phones to the AWS URL.

Before any new AWS writes, rollback can restart the source API and worker and return phones to their old project address. Set `AWS_ACTIVE_DB_NAME=arta` and redeploy only if the AWS endpoint itself must return to its previous database. The previous AWS database and the NAS deployment are not removed. Writes made after cutover stay in the imported database; preserve or reconcile them before sending phones back to the source. Keep the old database, source deployment and source backup until the migration has been accepted.

The database copy preserves installation, spot and capture IDs and receipt timestamps. If the phone's saved URL changes, join the new address and accept its **Update address** prompt after confirming it reports the same installation ID. Administrator access is stored per address and may need signing in again. Do not remove or reinstall the app; verify its locally saved captures after the change. The import does not alter phone data.
