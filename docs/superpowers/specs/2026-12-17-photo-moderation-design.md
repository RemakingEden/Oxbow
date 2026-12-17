# Photo moderation

People accept the community guidelines once on this installation before
contributing. The choice covers all spots and projects. Projects receive
photos before publication and may run automated checks. The app makes no
promise of human review.

During a blend, the photo menu targets the more visible published photo.
An equal blend selects the earlier photo. Administrators can delete a photo
from the timeline only when it is displayed on its own. A viewer can hide
it or its contributor on this device. Hidden photos
drop out of the slider and photo count. Both visitors and administrators
can view hidden photos fullscreen, restore them and manage **Hidden users**
in **Hidden photos**. The menu offers only local hiding for the viewer’s
own uploads. The app checks the project contributor ID and uses saved upload
records for older photos without an ID.

Only administrators see **Reported photos** and **Blocked users** in
**Project settings**. They can lift an upload block there. A report
sends the photo ID and a fixed reason to the project's administrator queue.
Administrators check that queue in the app. No email is sent.

Administrators can dismiss reports, block future uploads from a project
identifier, permanently delete a repeat photo or remove the entire spot
for a first photo. Blocking leaves existing photos and reports in place.
Photos without an identifier support individual actions only. The server requires a project-specific UUIDv4 token for staging, confirmation,
direct uploads and reporting. The public ID is the SHA-256 digest of that token.
The server rejects self-reports by comparing the digest with the photo’s
stored ID. The report contains no reporter ID. An upload block still allows
reports about other contributors. Clearing app data creates a new identity.

**Projects → Contributor IDs** shows a copyable public ID for each project.
The app checks for a block before opening the camera, including on retakes.
Repeat photos use the existing cooldown request. A new spot can still be
captured offline. If a block is first detected during review, the app keeps
the original on the device and omits alignment results and retake controls.
Both blocked screens offer an editable email draft to support@oxbowapp.io
with the project name and public contributor ID. The private token stays
out of the clipboard and email.
