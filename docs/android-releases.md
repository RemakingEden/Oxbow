# Android releases

## Local feature APKs

On a feature branch, run `scripts/build-feature-apk` from the repository root. It builds an ARM64 APK at `.local/artifacts/oxbow-feature-local-arm64.apk` with the visible label `Oxbow feature`. Its package ID is `org.rewilding.rewilding_app.feature.local`, so it installs beside production and has separate local data. The script gives each successful build a higher Android version code for in-place updates of this local feature app. It uses development signing and does not need the production keystore.

Pull requests run Flutter formatting, analysis, and tests without building or uploading a feature APK. Build locally with `scripts/build-feature-apk` when a tester needs an installable app. The PR checks also omit an iOS simulator build while iOS development is paused.

The [Android release workflow](../.github/workflows/android-release.yaml) publishes an ARM64 APK and SHA-256 checksum when Android app source or build inputs change on `main`. Changes only to documentation, backend, web, or app tests do not publish an APK. The workflow compares the app with the last published release, so a manual rerun or a change later reverted does not publish an unchanged app.

The workflow checks out the current `main` tip on reruns. It records the automatically prepared version in the release tag without pushing a version commit to protected `main`; a rerun can finish publishing a tag left by an earlier failed run. A maintainer can rerun it manually on `main` with **Run workflow** if publication fails. The [latest release](https://github.com/RemakingEden/oxbow/releases/latest) shows the current version; the [releases page](https://github.com/RemakingEden/oxbow/releases) keeps the history.

Release tags use `vMAJOR.MINOR.PATCH` and titles use `Oxbow MAJOR.MINOR.PATCH`. The `+BUILD` suffix is stored in `app/pubspec.yaml` at the release tag and becomes the APK's Android version code; it is not in the public tag. Releases automatically increase the patch version and Android build number unless the app's visible version was raised in the source. The workflow commits any automatic version change locally, builds and verifies the signed ARM64 APK, then tags and publishes that exact source commit. The release tag carries the versioned source; `main` stays protected. The workflow runs Flutter formatting, analysis and tests before building. Re-running a successful release at the same app code does not create another release. A fresh repository starts without the old tags; check that its first `app/pubspec.yaml` version and build number exceed the last published Android release before pushing to `main`.

Keep the app below `1.0.0` while the app is still in early development. A small change advances the patch version; a maintainer can set `0.2.0` in `app/pubspec.yaml` for a larger change. The `+` build number always increases, so Android can install updates.

## Signing

Every published APK uses one permanent release key. Android updates need both the same application ID (`org.rewilding.rewilding_app`) and signing certificate. Existing development installs use a different debug key and cannot be updated directly to the public release APK. Preserve local photos and pending uploads before replacing one of those installs.

The workflow reads four GitHub Actions secrets. Set them in a new repository before its first push to `main`. Their `ARTA_` names are retained so existing release signing keeps working:

| Secret | Value |
| --- | --- |
| `ARTA_RELEASE_KEYSTORE_BASE64` | Base64 of the release keystore file, with no line breaks |
| `ARTA_RELEASE_KEY_ALIAS` | Alias of the signing key in that keystore |
| `ARTA_RELEASE_KEY_PASSWORD` | Password of that key |
| `ARTA_RELEASE_STORE_PASSWORD` | Password of the keystore |

Keep an independent, secure backup of the keystore and passwords. Losing them prevents future updates under this application ID. Never commit the keystore, passwords or a generated APK to the repository. GitHub Actions decodes the keystore only on its temporary runner. Local development builds still use the existing debug configuration unless all four `ARTA_RELEASE_*` environment variables are set.

## Verify a published release

Confirm the release contains `oxbow-android-arm64.apk` and `SHA256SUMS.txt`. Install the exact APK on an ARM64 test device, launch it and check for startup crashes. For later releases, also install over the preceding release to check the update path. The ARM64 release is for compatible Android phones; iOS and other Android CPU architectures are not published by this workflow.

The release tag and GitHub's automatically attached source archive provide Oxbow's corresponding source under the [AGPLv3 licence](../LICENSE); keep them available with every APK. When moving to a fresh repository, retain the release signing key and application ID so existing installs can update, and point Obtainium users to the new repository.
