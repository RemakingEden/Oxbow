# How a photograph moves through Oxbow

This guide is for contributors changing the Android app. Start with the
[repository map](../../docs/repository-map.md) for feature ownership and tests.

## Startup and project identity

[`main.dart`](../lib/main.dart) creates the project, access, capture, and
shared-spot services. Projects are discovered through
[`projects/project_api.dart`](../lib/projects/project_api.dart), then saved by
[`projects/project_store.dart`](../lib/projects/project_store.dart). A project
connection is scoped to its backend installation ID **and** base URL. Do not
retarget an existing saved capture when a project's address changes.

## Capture, review, and upload

[`captures/capture_screen.dart`](../lib/captures/capture_screen.dart) manages
the camera state and actions; `capture_screen_layout.dart` holds its rendering.
[`captures/capture_library.dart`](../lib/captures/capture_library.dart)
coordinates local records and uploads. The durable capture record is in
[`captures/capture_record.dart`](../lib/captures/capture_record.dart), with
SQLite and photo files handled by `capture_store.dart`, `capture_repository.dart`,
and `capture_files.dart` in the same directory.

Saving an original and its stable capture ID happens before the app reports
success. Upload and review code in `capture_uploads.dart`, `capture_upload_api.dart`,
and `capture_review_api.dart` can retry without changing those IDs or bytes.
The backend can accept a review stage before it publishes the photo; a staged
or failed capture must remain recoverable on the phone. Start with
[`app/test/captures/`](../test/captures/) for a change to this flow, and use
`app/integration_test/` for camera, filesystem, or SQLite behavior.

## Published photos and the slider

[`spots/shared_spots.dart`](../lib/spots/shared_spots.dart) coordinates remote
spot reads. [`spots/spot_cache.dart`](../lib/spots/spot_cache.dart) keeps local
copies, and [`spots/spot_history_library.dart`](../lib/spots/spot_history_library.dart)
loads the timeline. [`spots/spot_photo_timeline.dart`](../lib/spots/spot_photo_timeline.dart)
handles selection and prefetch for the comparison slider;
`spot_photo_timeline_layout.dart` holds its rendering. It uses the original
reference photo and, when requested, ready stabilised derivatives for repeats.
The slider must still allow navigation past photos whose alignment failed.
Start with [`app/test/spots/`](../test/spots/) for cache, API, and widget tests.

The backend owns publication, moderation, quotas, deletion, and derived-photo
status. The app renders those states and sends actions; changes to their HTTP
shape also need [`api/openapi.yaml`](../../api/openapi.yaml) and tests on both
sides of the contract.
