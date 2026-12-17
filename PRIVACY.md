# Oxbow privacy policy

Effective 16 December 2026.

Oxbow is an app for photographing the same places over time. RemakingEden
publishes the app; each project connects to a backend chosen and operated by
that project's owner. For questions about the app's handling of data, contact
[privacy@oxbowapp.io](mailto:privacy@oxbowapp.io). For removal of data on a
particular project server, contact that project's operator.

## What the app handles

- **Photos and capture details.** Oxbow saves the full-quality photo on your
  device. It prepares a separate compressed photo for upload. Capture details
  can include the time, spot, location, camera orientation, and an identifier
  used to retry an interrupted upload. Published photos and spot details can
  be seen by other people who can access that project.
- **Location.** Oxbow asks for location permission when a feature needs your
  position, such as placing a new photo spot or showing your position on a
  map. It uses the position to place the spot and guide repeat photographs.
  A project's spot coordinates are sent to its backend and shown to people
  who can view the project. The app does not request background location.
- **Project connections and access.** Oxbow keeps project addresses and
  settings on your device. If you enter an administrator password, the app
  stores it in the device's protected credential storage and sends it to that
  project's backend when checking or using administrator access. You must
  authenticate on your device to show or copy a hidden password. While the
  password is visible, you can copy it without another prompt. Copying puts
  the password on the device clipboard, where other apps may read it.
  Oxbow requests removal after five minutes. On Android, removal may wait
  until you return to the app. This cannot erase copies already saved by
  other apps. Anyone you share the password with can administer the project.
  Oxbow does not create an individual user account for you.

The app connects directly to the project backend you choose. That backend
receives uploaded photos and capture details, as well as network information
such as your IP address. Depending on its configuration, the operator may use
cloud storage, photo alignment, or automated photo screening. The operator
controls that server, its logs, access, backups, and retention. Review a
project operator's own privacy information before joining or uploading.

The map requests tiles from the provider configured for a project (OpenStreetMap
by default). The tile provider receives network requests, including your IP
address and the area of the map being viewed. Its own privacy terms apply.

Oxbow does not include advertising, analytics, or in-app purchase SDKs, and
the app has no feature that sells user data. Data you choose to publish is
delivered to your chosen project backend for the features above.

## Community moderation

Oxbow remembers your agreement to the community guidelines, hidden photos
and hidden users on this device. Oxbow uses a random local key to generate
a different contributor token for each project address and installation.
The project receives this token for camera checks, uploads and reports.
Its server stores a hash with the photo and includes that identifier in
photo listings so people can hide other photos from the same contributor.
People can link contributions in that project. The identifier does not
require a name or an account.

Reporting sends the photo ID, reason and contributor token to the project.
The server checks whether the photo is yours and rejects self-reports.
It does not store your contributor ID with the report.
Administrators can dismiss reports, remove content and block
uploads from that identifier. Reports are kept until dismissed or the photo
is deleted. Administrators can review and lift upload blocks in Project
settings. Clearing app data resets local choices and the contributor key.
It does not erase reports or photos on the server.

You can view and copy your contributor IDs on the Projects page. If you tap
the support address after a block, Oxbow opens an email draft addressed to
support@oxbowapp.io with the project name and your contributor ID for that
project. You can edit or discard the draft before sending it.

## Security and retention

Oxbow normally uses HTTPS for project connections. You can explicitly allow
HTTP for a trusted local project; HTTP does not encrypt photos or
administrator access in transit. The app keeps local captures, project
settings, and caches until you remove the app or clear its data. Removing a
project from the app clears its saved administrator access, but keeps captured
photos on your device and does not delete anything from the project backend.
Photos you separately save to your device gallery remain there until you
delete them from the gallery.

Project operators decide how long uploaded data and backups remain on their
servers. An administrator can remove published photos and spots using Oxbow,
but copies in backups may remain for the operator's backup period. Ask the
project operator about its retention and deletion practices or to request
removal of data you uploaded. RemakingEden cannot delete data from an
independently operated project backend.

We may update this policy when Oxbow's data handling changes. The current
version is available from the app and at
[github.com/RemakingEden/Oxbow/blob/main/PRIVACY.md](https://github.com/RemakingEden/Oxbow/blob/main/PRIVACY.md).
