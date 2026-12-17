# Android releases

## Local feature APKs

On a feature branch, run `scripts/build-feature-apk` from the repository root. It builds an ARM64 APK at `.local/artifacts/oxbow-feature-local-arm64.apk` with the visible label `Oxbow feature`. Its package ID is `com.oxbowapp.oxbow.feature.local`, so it installs beside production and has separate local data. The script gives each successful build a higher Android version code for in-place updates of this local feature app. It uses development signing and does not need the production keystore.

Pull requests run Flutter formatting, analysis, and tests without building or uploading a feature APK. Build locally with `scripts/build-feature-apk` when a tester needs an installable app. The PR checks also omit an iOS simulator build while iOS development is paused.

The [Android release workflow](../.github/workflows/android-release.yaml) publishes a signed ARM64 APK, a signed Google Play App Bundle (`oxbow-play.aab`), and SHA-256 checksums when Android app source or build inputs change on `main`. Changes only to documentation, backend, web, or app tests do not publish an Android release. The workflow compares the app with the last published release, so a manual rerun or a change later reverted does not publish an unchanged app.

The workflow checks out the current `main` tip on reruns. It records the automatically prepared version in the release tag without pushing a version commit to protected `main`; a rerun can finish publishing a tag left by an earlier failed run. A maintainer can rerun it manually on `main` with **Run workflow** if publication fails. The [latest release](https://github.com/RemakingEden/oxbow/releases/latest) shows the current version; the [releases page](https://github.com/RemakingEden/oxbow/releases) keeps the history.

Release tags use `vMAJOR.MINOR.PATCH` and titles use `Oxbow MAJOR.MINOR.PATCH`. The `+BUILD` suffix is stored in `app/pubspec.yaml` at the release tag and becomes the Android version code; it is not in the public tag. Releases automatically increase the patch version and Android build number unless the app's visible version was raised in the source. The workflow commits any automatic version change locally, builds and verifies the signed APK and bundle, then tags and publishes that exact source commit. The release tag carries the versioned source; `main` stays protected. The workflow runs Flutter formatting, analysis and tests before building. Re-running a successful release at the same app code does not create another release. A fresh repository starts without the old tags; check that its first `app/pubspec.yaml` version and build number exceed the last published Android release before pushing to `main`.

Keep the app below `1.0.0` while the app is still in early development. A small change advances the patch version; a maintainer can set `0.2.0` in `app/pubspec.yaml` for a larger change. The `+` build number always increases, so Android can install updates.

## Recover a failed release

Check the failed step and whether the expected tag or GitHub release exists.
For a transient runner failure, retry the original run. If the workflow needs
a correction, follow the [hotfix procedure](../CONTRIBUTING.md#hotfixes).

A change confined to the workflow and documentation or scripts does not
trigger the Android app path filter. Once the fix reaches `main`, start a
**new run** using the corrected workflow. From the repository root, run

```sh
gh workflow run android-release.yaml --ref main
gh run list --workflow android-release.yaml --branch main --limit 3
```

Confirm the new run uses the corrected commit. The workflow checks for
unreleased app changes and can resume from an existing release tag. Leave
published tags intact. Follow [Verify a published release](#verify-a-published-release)
after publication.

## Signing

The Play app uses the application ID `com.oxbowapp.oxbow`. APKs published before this switch use `org.rewilding.rewilding_app`; Android treats them as a separate app. Old installs and their local data do not move into the new app. New GitHub APKs and Play installs can update each other only if Play App Signing uses the same app signing key as the GitHub APKs. When setting up the first Play release, supply the existing release key to Play App Signing if that update path is wanted. The current workflow uses that key to sign both files; Google can use it as the upload key until a separate upload key is registered. Existing development installs use a different debug key and cannot be updated directly to the public release APK.

The workflow reads four GitHub Actions secrets. Set them in a new repository before its first push to `main`. Their `ARTA_` names are retained so existing release signing keeps working:

| Secret | Value |
| --- | --- |
| `ARTA_RELEASE_KEYSTORE_BASE64` | Base64 of the release keystore file, with no line breaks |
| `ARTA_RELEASE_KEY_ALIAS` | Alias of the signing key in that keystore |
| `ARTA_RELEASE_KEY_PASSWORD` | Password of that key |
| `ARTA_RELEASE_STORE_PASSWORD` | Password of the keystore |

Keep an independent, secure backup of the keystore and passwords. Losing them prevents future updates under this application ID. Never commit the keystore, passwords or a generated APK to the repository. GitHub Actions decodes the keystore only on its temporary runner. Local development builds still use the existing debug configuration unless all four `ARTA_RELEASE_*` environment variables are set.

## Verify a published release

Confirm the release contains `oxbow-android-arm64.apk`, `oxbow-play.aab`, and `SHA256SUMS.txt`. Install the exact APK on an ARM64 test device, launch it and check for startup crashes. For later releases, also install over the preceding release to check the update path. Upload the AAB to Play Console; it is a publishing file and cannot be installed directly. Confirm that Play Console accepts its package ID, target API and signing certificate before submitting for review. The ARM64 APK is for compatible Android phones; Google Play generates device-specific APKs from the AAB.

Before Play review, confirm that the in-app privacy policy URL and the website's privacy policy link both work publicly. Set that policy URL in Play Console and complete the Data safety, permissions, content rating and store listing declarations against the actual release build. Supply reviewers with a stable HTTPS demo project URL, any administrator access needed to exercise protected features, and short instructions for joining the project and capturing a photo. The default one-hour photo cooldown may affect repeated capture checks, so describe it in the review instructions. Do not put review credentials in the repository. The Play listing link is `https://play.google.com/store/apps/details?id=com.oxbowapp.oxbow`; it becomes public when Google publishes the listing.

The release tag and GitHub's automatically attached source archive provide Oxbow's corresponding source under the [AGPLv3 licence](../LICENSE); keep them available with every APK. When moving to a fresh repository, retain the release signing key and application ID so existing installs can update, and point Obtainium users to the new repository.
