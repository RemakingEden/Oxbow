# Google Play submission preparation

This guide records the checks that cannot be proved by the source tree or the
GitHub APK release. Complete them in Play Console and on the Android build you
intend to submit. Keep reviewer credentials out of this repository.

## Policy and data

1. Open the [public privacy policy](https://github.com/RemakingEden/Oxbow/blob/main/PRIVACY.md)
   without signing in and use that URL in Play Console. The app's **Projects**
   screen also links to it. Confirm `privacy@oxbowapp.io` receives mail before
   submitting. Review the policy whenever the app or a supplied backend
   changes how it handles data.
2. Complete Play Console's Data safety form from the actual release build.
   Check photos, spot coordinates and location, capture metadata, project
   addresses, administrator credentials, map tile requests, and the behavior
   of any connected project backend. The app sends data to independently
   operated backends; do not assume that all project operators retain or
   process it identically. Keep the form consistent with the policy.
3. Oxbow currently has no individual user account creation, advertising, or
   in-app purchases. Recheck those declarations if the product changes. The
   project password is shared administrator access, not a user account.

## Reviewer access

Provide a stable HTTPS project that reviewers can join and explore. It should
already have a spot and photographs so the map and timeline are usable. Test
the exact URL from a fresh install on a phone. In Play Console's app access
instructions, give the project URL, steps to join it, and any administrator
credential needed to review restricted features. Keep it available throughout
review; enter credentials in Play Console, never in screenshots or this guide.
Screenshots and the listing must show the submitted build's real behavior.

## Android package and quality

- New Play apps require an Android App Bundle. Build and upload a signed AAB
  for `org.rewilding.rewilding_app`; the GitHub release workflow currently
  publishes an APK. Confirm the Play signing and upload keys against the
  existing off-Play APK, then check package registration in Play Console.
- The `v0.1.9` GitHub APK contains 2,086,696 uncompressed DEX bytes, below
  Google's 10 MB floor for its February 2027 DEX optimization requirement.
  Check the **uploaded AAB** in Play Console's App Bundle Explorer; its
  measurements are authoritative. Enable and test code shrinking if the
  uploaded bundle actually needs it. Review memory and bitmap metrics once
  Play has device data.
- On a real device, test camera, location, sensors, gallery saving, permission
  denial, and retry. Confirm the merged release manifest requests only the
  permissions the app uses. Before targeting Android 17/API 37, review the
  location button policy for one-time precise location access.
- The app accepts `oxbow://` links after validating the target HTTPS project
  URL. Custom schemes cannot be verified with `assetlinks.json`; add a
  verified HTTPS App Link when a website domain and signing certificate are
  chosen. Test links from an untrusted source before submission.
- If the Play developer account is a personal account created after
  13 November 2023, complete the required closed test with 12 opted-in
  testers for 14 consecutive days before applying for production access.

Google's [review access](https://support.google.com/googleplay/android-developer/answer/15748846),
[User Data](https://support.google.com/googleplay/android-developer/answer/10144311),
[App Bundle](https://developer.android.com/guide/app-bundle), and
[technical quality](https://support.google.com/googleplay/android-developer/answer/17492799)
guidance should be checked again when submitting.
