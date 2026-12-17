# Oxbow mobile app

This Flutter app connects to independently hosted Oxbow projects. These setup and build steps are for app contributors; to run only a project backend, use the [repository quick start](../README.md#deploy-a-local-backend).

## Develop locally

Install Flutter **3.47.9**, Java **17**, and the Android SDK. Start an Android emulator and run `flutter doctor` to check the toolchain. From `app/`, run:

```sh
flutter pub get --enforce-lockfile
flutter run
```

To connect the emulator to a backend started on the same computer, join `http://10.0.2.2:3000` in **Projects** and turn on **Allow insecure HTTP**. See the [self-hosting guide](../docs/self-hosting.md#connect-a-phone-on-your-local-network) for phone access.

Before a pull request, run:

```sh
dart format --output=none --set-exit-if-changed lib test integration_test
flutter analyze
flutter test
flutter build apk --debug
```

The debug APK is at `app/build/app/outputs/flutter-apk/app-debug.apk` relative to the repository root. See the [Android release guide](../docs/android-releases.md) for signing and publication.

For code changes, read the [app data-flow guide](docs/data-flow.md) to follow a
photo from camera to local storage, upload, and the published slider. Find the
nearest tests in the [repository map](../docs/repository-map.md).

## Android camera and moderation test

Use an Android emulator with a rear camera and grant camera permission when prompted. Start a disposable local backend with visitor spot creation enabled, zero publication interval, image compression disabled and empty report and block lists. The test creates a spot and takes two photos with the device camera at a fixed test location.

From `app/`, set `TEST_ADMIN_PASSWORD` to the disposable project's administrator password and run

```sh
flutter test -d emulator-5554 \
  --dart-define=CAMERA_E2E_BASE_URL=http://10.0.2.2:3000 \
  --dart-define=MODERATION_E2E_PASSWORD="${TEST_ADMIN_PASSWORD:?}" \
  integration_test/live_backend_repeat_capture_test.dart
```

The password is compiled into the test APK. Use a throwaway password and discard the project after the run. The moderation steps use three separate local profiles, block and unblock the uploader, and delete the reported photo. Omit the password define to run only the capture and upload checks.

## Project connections and spot photos

The Projects form accepts HTTPS addresses by default. **Allow insecure HTTP** is an explicit choice for one join and resets after a successful connection. An HTTP project sends photos and administrator access without transport encryption; use it only with a project you trust. Saved HTTP projects can still refresh and upload. QR and app links continue to require HTTPS. See the [private local backend guidance](../docs/self-hosting.md#connect-a-phone-on-your-local-network) before using HTTP on a phone.

On a spot, choose a stabilisation method to show **Only stabilised photos**. When enabled, the slider keeps the reference photo and repeats whose selected method has a ready stabilised image. Photos still processing, failed, or saved only on the phone are hidden from the slider until ready or until the switch is off. Choosing **Original** shows every photo without changing the saved filter choice. Project operators set the initial switch state with `STABILISATION_ONLY_DEFAULT` in the [backend settings](../backend/README.md); the example leaves it off. After someone changes the switch, their choice applies to every project and survives app restarts.

## Project links

The Android app accepts `oxbow://open` links with a URL-encoded HTTPS `projectUrl` and optional `spotId` UUID. Older `arta://open` links still work. A saved project opens its map or spot directly. For a new project, Oxbow shows its name and server address and asks before saving it. The linked spot opens after confirmation; a map link returns to the map.

For example, after installing the app on an emulator, run:

```sh
adb shell am start -a android.intent.action.VIEW -d 'oxbow://open?projectUrl=https%3A%2F%2Fphotos.example.org'
```

The [web viewer](../web/README.md) makes these links from its **Open in app** button. Scanning a website QR currently opens the viewer; tap **Open in app** to hand the destination to an installed app. A direct APK install cannot automatically pass a previously viewed web link to the app, so return to the viewer after installing and tap that button. The parser also accepts the viewer's HTTPS link format for a future Play Store flow. Opening a scanned website QR directly in the installed app requires a chosen website domain, a verified Android App Link, and an asset links file. Passing the link through a Play Store install requires Install Referrer integration when the store listing is set up.
