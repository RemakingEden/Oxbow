# Contributing to Oxbow

Thanks for helping with Oxbow. Start with a small issue or a bug you can
reproduce. If a change affects several parts of the app or its data model,
describe the approach in an issue before writing it so others can weigh in.

## Branches and pull requests

Oxbow uses three stages:

1. Create a `feature/<short-description>` or `fix/<short-description>` branch
   from the current `development` branch. Keep each pull request focused.
2. Open a pull request **into `development`**. Explain the user-visible change,
   link the issue if there is one, describe tests run, and call out data or API
   migrations. A maintainer reviews and merges it after checks pass.
3. When a set of changes is ready for release, a maintainer opens a pull
   request from `development` into `main`. A merge to `main` is the release
   boundary; the Android workflow builds the signed production APK there.

The repository starts with a clean public history. Its `development` branch
will be created before accepting feature pull requests. Do not merge your own
pull request or push directly to `main`. Maintainers may use a `fix/` branch
from `main` for an urgent release fix, then carry that fix back to
`development`.

## Set up and find the code

Follow the [local setup](README.md#run-it-locally), then use the
[repository map](docs/repository-map.md) to find the feature owner and nearest
test. The [app data-flow guide](app/docs/data-flow.md) explains capture,
upload, and photo loading. The [code style guide](docs/code-style.md) describes
naming, boundaries, error handling, and migration rules.

Make one change at a time and test the closest behavior first. Before a pull
request, run the relevant checks from [Build and test](README.md#build-and-test)
and the [repository map](docs/repository-map.md#choosing-a-check). Update
[`api/openapi.yaml`](api/openapi.yaml) when request or response behavior
changes. Add a **new** migration for a deployed schema change; do not edit an
existing migration. Preserve original photo bytes, capture IDs, installation
scope, and interrupted-upload recovery.

The public PR checks run Flutter, backend, web, and Python tests. The Android
release APK is built when changes reach `main`; a local feature APK can be
built with [`scripts/build-feature-apk`](scripts/build-feature-apk). Device
tests matter for camera, SQLite, and filesystem behavior that widget tests
cannot prove.

## Reporting problems

Use a GitHub issue for bugs or proposed features. Include reproduction steps,
expected and actual behavior, app and backend versions, and relevant logs with
project addresses, photos, tokens, and personal data removed.

For a security issue, follow [SECURITY.md](SECURITY.md) rather than opening a
public issue.
