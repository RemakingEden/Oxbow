# Repository scripts

Run these commands from the repository root. They support project operators and
Android developers; the application does not call them at runtime. Keep project
secrets in a private `.env`, never in command arguments or this directory.

## Back up or restore a local project

| Command | Purpose |
| --- | --- |
| [`backup-project`](backup-project) | Make a sealed backup of one Docker Compose project's database and photos. Set `COMPOSE_PROJECT_NAME` and provide a new destination directory. |
| [`restore-project`](restore-project) | Restore a completed backup into a **fresh**, empty Compose project. Set `COMPOSE_PROJECT_NAME` for the destination. |

Both commands call [`project-maintenance`](project-maintenance), which checks the
project and backup before changing services. Follow the
[backup and restore guide](../docs/operations/backup-restore.md) for prerequisites,
commands, downtime, and recovery steps.

## Deploy or import an AWS project

| Command | Purpose |
| --- | --- |
| [`deploy-aws-micro-project`](deploy-aws-micro-project) | `plan`, `apply`, or show `status` for the lower cost, single EC2 project. |
| [`deploy-aws-project`](deploy-aws-project) | `plan`, `apply`, show `status`, or print `dns-records` for the Fargate/Aurora project. |
| [`import-aws-micro-project`](import-aws-micro-project) | `plan` a sealed Compose backup, then `run` its import into a new, inactive database on an existing micro project. |
| [`import-aws-project`](import-aws-project) | The equivalent import for an existing Fargate/Aurora project. |

The deploy commands read the repository `.env` by default and accept
`--env-file` for another private file. Review a `plan` before `apply`. Import
commands take `plan|run BACKUP_DIRECTORY NEW_DATABASE_NAME` and also accept
`--env-file`; importing does not switch the live API to that database. See the
[backend deployment guide](../backend/README.md) and the matching
[micro](../docs/operations/compose-to-aws-micro.md) or
[Fargate](../docs/operations/compose-to-aws.md) import procedure before running
them.

## Build or check an Android APK

| Command | Purpose |
| --- | --- |
| [`build-feature-apk`](build-feature-apk) | Build a local ARM64 feature APK and copy it to `.local/artifacts/oxbow-feature-local-arm64.apk`. It assigns a local build number and needs Flutter plus the Android toolchain. |
| [`check-phone-apk-update`](check-phone-apk-update) | Before `adb install -r`, compare the built ARM64 release APK with the copy installed on a specified phone. It checks the package ID, signing certificate, and that the new version code is higher. It does **not** install anything. |

For a phone update, first build the APK, find the device serial with `adb devices`,
then run `scripts/check-phone-apk-update DEVICE_SERIAL`. See the
[Android release guide](../docs/android-releases.md) for release builds and
signing. [`prepare_android_release.py`](prepare_android_release.py) is used by
the `main` release workflow to select the next version and may update
`app/pubspec.yaml`; it is not needed for a local feature build.

## Supporting code and checks

The `deploy_aws_*.py` and `import_aws_*.py` files implement the AWS entry
points. [`aws_migration_bundle.py`](aws_migration_bundle.py) validates sealed
backups before import. The `test_*.py` files check those deployment, import,
bundle, and release version rules; run them from the repository root with
`python3 -m unittest discover -s scripts -p 'test_*.py'`.
