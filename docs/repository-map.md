# Repository map

Use this map to find the owner of a change and its nearest test. Read [the code style guide](code-style.md) before editing. `api/openapi.yaml` is the HTTP contract between the mobile app and each independent project backend.

## Mobile app

`app/lib/main.dart` creates the app's project, capture, access, and shared-spot services. `app/lib/app_theme.dart` owns the field notebook colour scheme. The feature directories own their state and UI:

| Directory | Owns | Start with these tests |
| --- | --- | --- |
| `app/lib/projects/` | Project discovery, saved connections, colours, map visibility, and project screens | `app/test/projects/` |
| `app/lib/access/` | Administrator secret storage, verification, and access UI | `app/test/access/` |
| `app/lib/map/` | Combined map, markers, and map controls | `app/test/map/` |
| `app/lib/captures/` | Camera flow, original files, local records, review, and upload retries | `app/test/captures/` |
| `app/lib/spots/` | Published spots, remote reads, local caches, descriptions, and photo timeline | `app/test/spots/` |

The widget tests use fakes at network and device boundaries. `app/integration_test/` covers camera, filesystem, SQLite, lifecycle, and live-backend flows on a device. Android platform code is in `app/android/app/src/main/kotlin/`; iOS app delegates are in `app/ios/Runner/`.

Follow a capture from `captures/capture_screen.dart` through `capture_library.dart`, `capture_repository.dart`, and `capture_store.dart`/`capture_files.dart`. Uploads run through `capture_uploads.dart` and `capture_upload_api.dart`. The [app data-flow guide](../app/docs/data-flow.md) explains the full path. A saved capture's original bytes, identifier, and project scope must survive retries and connection changes.

## Project backend

`backend/src/server.ts` starts the process, runs migrations and reconciliation, and opens the listener. `backend/src/app.ts` assembles routes for tests without starting a server. `backend/src/config.ts` validates environment settings. `backend/src/database.ts` applies ordered SQL files from `backend/migrations/`; add a migration instead of changing a deployed one.

| Directory | Owns | Start with these tests |
| --- | --- | --- |
| `backend/src/projects/` | Project discovery and installation identity | `backend/src/projects/*.test.ts` |
| `backend/src/access/` | Administrator access checks | `backend/src/access/*.test.ts` |
| `backend/src/spots/` | Capture validation, photo files, storage, feeds, and spot routes | `backend/src/spots/*.test.ts` |
| `backend/src/reviews/` | Staged photo review, promotion, and cleanup | `backend/src/reviews/*.test.ts` |
| `backend/src/stabilisation/` | Derived-image jobs, claims, and processor results | `backend/src/stabilisation/*.test.ts` |
| `backend/src/maintenance/` | Backup, restore, deployment checks, and inventory | `backend/src/maintenance/*.test.ts` |

The image processor is `backend/stabilisation/align.py`, with tests beside it. `scripts/` holds operator entry points for backup, restore, and phone APK checks. `docs/operations/` explains recovery procedures. Keep the backend's photo files and database transitions recoverable; they cannot commit atomically.

## Choosing a check

- For a mobile feature, run its nearest `app/test/` tests, Dart formatting, and `flutter analyze`. Run `flutter test` before a PR. Build and launch a fresh Android APK for a device handoff; see the [Android release guide](android-releases.md) for signing and publication.
- For a backend feature, run its nearest TypeScript tests, `npm run format:check`, `npm run lint`, and `npm run typecheck`. Database tests require a disposable PostgreSQL instance; see the [backend development guide](../backend/README.md#develop-and-test).
- For processor changes, run `backend/stabilisation/test_align.py` as well. For HTTP behavior changes, update `api/openapi.yaml` and the app and backend contract tests together.
- For native behavior, use the matching `app/integration_test/` test on a device. A simulator build or widget test does not verify native camera or storage behavior.

The pull request workflow is `.github/workflows/ci.yaml`: web checks, backend checks and build, Python stabilisation and script tests, and Flutter formatting/analysis/tests. It cancels superseded runs for the same PR and does not build APKs or iOS apps. Local feature builds use `scripts/build-feature-apk`. The `main` workflow publishes a signed production APK as a stable GitHub release when app source or build inputs change. Device tests and phone handoff builds are local checks. The [contribution guide](../CONTRIBUTING.md) explains the `development` to `main` release flow.
