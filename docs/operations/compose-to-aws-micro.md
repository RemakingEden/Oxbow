# Move an existing project to the AWS micro

This procedure imports a sealed Docker Compose backup into a fresh, inactive PostgreSQL database on an existing AWS micro instance. The source database and photos stay untouched. Use the [micro deployment guide](../../infra/aws-micro/README.md) to create the destination first. The [Fargate import guide](compose-to-aws.md) uses a different task and does not apply to the micro.

The importer accepts format-2 PostgreSQL 16 backups at schema 7, 9, or 11 with no pending observations or review stages. It verifies the seal, exact file inventory, and every file checksum before uploading. The one-off migration container checks database identity, row counts, photo references and bytes before writing a receipt. Schema 7 is advanced to 9 in the inactive database; the normal API startup applies remaining migrations after activation. Schema 9 and 11 dumps restore directly. Keep the backup private: it contains photographs and metadata.

## Rehearse before cutover

On the source host, use the checkout and `config/.env` that are running that
project. Older volume-backed checkouts may use a root `.env`; set
`PROJECT_ENV_FILE` to the file that deployment actually uses. Allow pending
uploads and reviews to finish, then take a sealed backup:

```sh
COMPOSE_PROJECT_NAME=your-source-project PROJECT_ENV_FILE=config/.env \
  scripts/backup-project /private/backups/project-rehearsal
```

Transfer the whole backup directory privately to the operator machine. Keep an independent copy. For this command the destination `.env` must point at the already deployed micro, with its project slug, region, domain, project name, administrator secret and state key. Match the backup's public project settings unless changing them deliberately. Use a new database name that is not `arta` or the currently active database:

```sh
scripts/import-aws-micro-project plan /private/backups/project-rehearsal import_rehearsal
scripts/import-aws-micro-project run /private/backups/project-rehearsal import_rehearsal
```

`plan` only validates local backup bytes. `run` stages the sealed bundle under a temporary prefix in the destination photo bucket, builds an ARM64 migration image, and runs it on the instance through Systems Manager. The database password stays on the instance. It creates a new database and verifies a receipt without switching the API. Staged bundle objects expire after seven days; the imported database and photos do not. A failed import can leave an incomplete inactive database. Inspect it and retry with a different fresh name. Never overwrite a database or a photo key with different bytes.

Check the receipt's installation ID, project settings, counts, schema version and photo count against the source. For rehearsal, leave the API on its existing database. When the source has stopped accepting writes, take a fresh final backup and import it into another new database name.

## Activate the final import

Keep the source API and worker stopped after the final backup until the new endpoint is verified. In the destination private `.env`, set `AWS_ACTIVE_DB_NAME` to the receipt's database and `AWS_MICRO_EXPECTED_INSTALLATION_ID` to the receipt's installation ID. The deployment refuses a database switch without the expected identity and checks that identity before replacing the running API. Run from a committed branch:

```sh
scripts/deploy-aws-micro-project plan
scripts/deploy-aws-micro-project apply
```

The Terraform plan normally reports no infrastructure changes. Before directing phones to the new URL, check `/health/ready`, `/api/v1/project`, spot and observation counts, one original image checksum, an aligned image if available, and a new upload. The imported installation ID must match the source. If the URL changes, users must accept the app's explicit **Update address** prompt; queued uploads are tied to the old address and need to finish before cutover. Administrator access may need to be entered again. Do not uninstall the app.

The original source and its backup are the rollback path. Writes accepted on the micro after cutover will not appear on the old source; preserve or reconcile them before sending phones back. Keep the old database, source deployment and final backup until the migration is accepted. The micro stores PostgreSQL on its encrypted root disk and makes daily S3 dumps, so verify a fresh dump after cutover.
