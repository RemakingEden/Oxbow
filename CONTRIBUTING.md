# Contributing to Oxbow

Thanks for helping with Oxbow. Start with a small issue or a bug you can
reproduce. If a change affects several parts of the app or its data model,
describe the approach in an issue before writing it so others can weigh in.

## Branches and pull requests

Oxbow uses three stages:

1. Create a `feature/<short-description>`, `fix/<short-description>`, or
   `docs/<short-description>` branch
   from the current `development` branch. Keep each pull request focused.
2. Open a pull request **into `development`**. Explain the user-visible change,
   link the issue if there is one, describe tests run, and call out data or API
   migrations. A maintainer reviews and merges it after checks pass.
3. When a set of changes is ready for release, a maintainer opens a pull
   request from `development` into `main`. A merge to `main` is the release
   boundary; the Android workflow publishes an APK when app source or build
   inputs changed.
4. Immediately after the release merges, open a pull request from `main` back
   into `development`, before merging more development work. Merge it with a
   merge commit so `development` includes the release commit in its history.
   Do not squash or rebase the sync pull request. If `development` has already
   advanced and its up-to-date rule blocks the direct pull request, create a
   short-lived branch from `development`, merge `main` into that branch, and
   merge the branch into `development` by pull request with a merge commit.

All changes, including documentation and infrastructure, follow this pull
request flow. Do not push directly to `development` or `main`, or merge your
own pull request. Maintainers may use a `fix/` branch from `main` for an
urgent release fix, then carry that fix back to `development` through a pull
request.

## Set up and find the code

For a local project backend, follow the [quick start](README.md#deploy-a-local-backend).
For development setup and checks, use the
[mobile](app/README.md#develop-locally),
[backend](backend/README.md#develop-and-test), or
[web](web/README.md#check-a-change) guide. The
[repository map](docs/repository-map.md) names feature owners and nearest
tests. The [app data-flow guide](app/docs/data-flow.md) explains capture,
upload, and photo loading. The [code style guide](docs/code-style.md) describes
naming, boundaries, error handling, and migration rules.

Make one change at a time and test the closest behavior first. Operator script
checks are in the [scripts README](scripts/README.md#supporting-code-and-checks).
Update [`api/openapi.yaml`](api/openapi.yaml) when request or response behavior
changes. Add a **new** migration for a deployed schema change; do not edit an
existing migration. Preserve original photo bytes, capture IDs, installation
scope, and interrupted-upload recovery.

The public PR checks run Flutter, backend, web, and Python tests. The Android
release APK is built when app changes reach `main`; a local feature APK can be
built with [`scripts/build-feature-apk`](scripts/build-feature-apk). Device
tests matter for camera, SQLite, and filesystem behavior that widget tests
cannot prove.

## Reporting problems

Use a GitHub issue for bugs or proposed features. Include reproduction steps,
expected and actual behavior, app and backend versions, and relevant logs with
project addresses, photos, tokens, and personal data removed.

For a security issue, follow [SECURITY.md](SECURITY.md) rather than opening a
public issue.
