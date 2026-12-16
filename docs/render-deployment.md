# Deploy one Oxbow project on Render

Use the button in the [README](../README.md#deploy-a-project-backend).
It creates an API service, managed PostgreSQL database,
and persistent photo disk in Render's Frankfurt region. The database is only
reachable from Render's private network. The API has a public HTTPS address.

## Cost and capacity

| Item | Monthly cost |
| --- | ---: |
| API and SIFT alignment service, 512 MB RAM | $7 |
| PostgreSQL | $6 |
| 1 GB database storage | $0.30 |
| 5 GB photo disk | $1.25 |
| **Starting total** | **$14.55** |

These are approximate US dollar list prices from [Render's pricing
page](https://render.com/pricing), checked in December 2026. More disk,
database storage, outbound bandwidth, and any taxes add to the bill. A Render
Hobby workspace has no separate monthly subscription. Photo alignment runs in
the same service as the API because a Render disk can attach to only one
service. The 512 MB size is experimental for SIFT alignment. Monitor the
service's memory, restarts, and alignment results while testing real photos.
Concurrent users and uploads share that small service with SIFT, so a busy
project can slow down or run out of memory. The low-cost AWS micro deployment
also has limited capacity; the larger AWS deployment gives alignment its own
worker with more memory.

Oxbow keeps the full-quality capture on the phone. For this Render deployment,
the app uploads a separate JPEG with a maximum edge of 1000 pixels at quality
85 and checks that it is at most 5 MiB. Render stores those exact uploaded bytes
and refuses photos above either limit. The alignment worker can reduce larger
stored photos to at most 1 million pixels when processing them. A busy service
can still run out of memory on the 512 MB plan.

The Blueprint allows 24 uploads or 120 MiB per project and 12 uploads or
60 MiB per spot each UTC day. It also waits one hour between visitor photos
at the same spot. Oxbow checks that wait when someone selects **Take another
photo** and shows the remaining time before opening the camera. Render checks
again at upload in case another person publishes during capture. You can
adjust these limits on the service's **Environment** page.
For a Blueprint created before these limits were added, use **Manual sync**
on the Blueprint page to apply them, then deploy the updated API service.

If it runs out of memory, increase the service plan in Render; the 2 GB plan
is $25/month for the service, making the estimated total $32.55/month.

## Deploy and join

1. Select the button in the README and sign in to Render. Confirm that
   **Blueprint Path** is `render.yaml`.
2. Give the Blueprint a name and enter your project's public name for
   `PROJECT_NAME`. Enter a unique administrator password of at least eight
   characters for `ADMIN_PASSWORD_MIN_8_CHARACTERS_CHOOSE_STRONG_PASSWORD`.
   A longer password or a multiword passphrase works. Use a password manager
   to create and store one that is difficult to guess. Review the
   services and their cost, then select **Deploy
   Blueprint**. Wait for the API service to show a successful deployment.
   `PROJECT_NAME` controls the name shown in Oxbow. The Render service and its
   URL use the Blueprint's fixed `oxbow-project` service name; Render may add
   a suffix if that name is already taken.
3. In your Render Blueprint, select the web service (for example,
   `oxbow-project`). Its `https://…onrender.com` URL is shown at the top of the
   service page. Open that URL and add `/api/v1/project` to check the public
   project name. Copy only the base URL into Oxbow's **Projects → Join
   project** screen.
4. To create spots when visitor spot creation is restricted, type the same
   password into Oxbow's **Administrator access** screen. Keep it private and
   save it in a password manager. It is the credential for this project alone.

Render prompts for the password during the first Blueprint deployment; it
does not suggest one or enforce complexity. The backend rejects passwords
shorter than eight characters when it starts. To change the password after
deployment, edit the administrator credential on the service's
**Environment** page. Blueprint sync does not prompt for a new value.

## Data and updates

Render keeps uploaded photos on the attached disk and project records in
PostgreSQL. The 5 GB disk grows only when you increase it from the Render
service's **Disk** page. It cannot be reduced later. Render takes a photo disk
snapshot about once daily and keeps snapshots for seven days. Paid PostgreSQL
has point-in-time recovery; check your workspace's current recovery window in
Render. Restoring one store without the other can leave missing photos or
unreferenced files. Keep independent copies of both for important projects.

Automatic application deploys are off so a change in the source repository
does not unexpectedly alter your project. To update intentionally, review the
release notes and make a manual deploy from the API service's **Deploys** page.
Back up the database and photos first. The disk allows one API instance and
causes a short interruption during each deploy.

This setup does not configure a public-edge rate limiter or nudity screening.
It is intended for small projects with trusted participants. The [AWS
deployment](../backend/README.md#deploy-a-project-on-aws) includes the supplied
public-facing protections. Render's public URL should be treated as permanent
once phones have joined; changing it requires updating project addresses in
the app.
