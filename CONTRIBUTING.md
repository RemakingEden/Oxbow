# Contributing to Oxbow

Thanks for helping with Oxbow. Start with a small issue or a bug you can
reproduce. If a change affects several parts of the app or its data model,
describe the approach in an issue before writing it so others can weigh in.

## Branches and pull requests

Use a pull request for every change, including documentation and infrastructure.
Do not push directly to `development` or `main`, or merge your own pull request.

1. Start a `feature/`, `fix/` or `docs/` branch from current `development`.
2. Open a PR into `development`. Describe the change, link any related issue,
   report test results and call out data or API migrations. A maintainer
   reviews and merges it after checks pass.
3. For a release, open a PR from `development` into `main`. After it merges,
   [sync the branches](#sync-after-a-release-or-hotfix).

The required `changes` check accepts PRs into `main` only from `development`
or a named `hotfix/` branch.

### Merge strategy

| Pull request | Target | GitHub merge method |
| --- | --- | --- |
| `feature/*`, `fix/*` or `docs/*` | `development` | Squash and merge |
| `development` (release) | `main` | Create a merge commit |
| `main` or a temporary sync branch | `development` | Create a merge commit |
| `hotfix/*` | `main` | Squash and merge |

Squashing a short-lived branch keeps each change in one commit. A release
merge records which development commits reached production. Squashing or
rebasing a release loses that link, so GitHub can list previously released
commits again even after a sync back to `development`.

Before a release, fetch both branches and compare the commit list with the
file changes. A sync merge can appear in the list without changing any files.

```sh
git fetch origin
git log --oneline origin/main..origin/development
git diff --stat origin/main...origin/development
```

### Hotfixes

Maintainers can use this exception for an urgent production incident or a
failed release. Keep routine fixes and features on the normal path.

1. Start with a clean working tree and branch from the latest `origin/main`. For example, run

   ```sh
   git fetch origin main
   git switch --no-track -c hotfix/android-release-verification origin/main
   ```

2. Reproduce the failure, apply the smallest relevant fix and test it. If
   the fix already has a PR against `development`, cherry-pick only the
   relevant commit. Link the replacement PR before closing the original.
3. Check the diff against `origin/main`, push the hotfix branch and open a
   PR **into `main`** titled **HOTFIX** followed by a short description.
   Include the impact, verification results and any recovery steps.
4. Obtain the usual review and wait for required checks. If `main` advances,
   update from `main` and retest. Do not merge `development` into the hotfix.
5. After merge, open the sync PR immediately. Verify recovery, including
   [restarting a failed Android release](docs/android-releases.md#recover-a-failed-release)
   when applicable.

### Sync after a release or hotfix

Immediately open a PR from `main` into `development` before merging any
further development work. Use a **merge commit** to preserve ancestry.
Do not squash or rebase the sync, even if the files already match.

If the up-to-date rule blocks the direct PR, branch from current
`origin/development`, merge `origin/main` into that branch and resolve any
conflicts there. Open a replacement PR into `development` and merge it with
a merge commit. After fetching both branches, verify the sync with
`git merge-base --is-ancestor origin/main origin/development`.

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
