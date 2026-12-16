# Deploy one Oxbow project on Render

Use the two buttons in the [README](../README.md#deploy-a-project-backend).
Each deployment creates a separate API service, managed PostgreSQL database,
and persistent photo disk in Render's Frankfurt region. The database is only
reachable from Render's private network. The API has a public HTTPS address.

## Choose a setup

| Item | Basic | With photo alignment |
| --- | ---: | ---: |
| API service | $7/month, 512 MB RAM | $25/month, 2 GB RAM |
| PostgreSQL | $6/month | $6/month |
| 1 GB database storage | $0.30/month | $0.30/month |
| 5 GB photo disk | $1.25/month | $1.25/month |
| **Starting total** | **$14.55/month** | **$32.55/month** |

These are approximate US dollar list prices from [Render's pricing
page](https://render.com/pricing), checked in December 2026. More disk,
database storage, outbound bandwidth, and any taxes add to the bill. A Render
Hobby workspace has no separate monthly subscription. Photo alignment runs in
the same service as the API because a Render disk can attach to only one
service. The Basic setup has alignment off. A new project cannot switch
between these two blueprints just by clicking the other button; changing an
existing project requires updating its service plan and settings.

## Deploy and join

1. Pick a button in the README and sign in to Render. Confirm that **Blueprint
   Path** is `deploy/render/basic.yaml` or `deploy/render/alignment.yaml`,
   matching the button you picked. If Render shows a different path, enter the
   matching path before continuing.
2. Give the Blueprint a name and enter your project's public name for
   `PROJECT_NAME`. Use a password manager to generate at least four random
   lowercase words, separated by single spaces, and enter them for
   `ADMIN_SECRET`. Review the services and their cost, then select **Deploy
   Blueprint**. Wait for the API service to show a successful deployment.
3. Open the API service's `https://…onrender.com` URL and add
   `/api/v1/project` to check its public project name. Copy only the base URL
   into Oxbow's **Projects → Join project** screen.
4. To create spots when visitor spot creation is restricted, type the same
   passphrase into Oxbow's **Administrator access** screen. Keep it private and
   save it in a password manager. It is the credential for this project alone.

Render prompts for the passphrase during the first Blueprint deployment; it
does not suggest one. Generate the words randomly in a password manager rather
than choosing a memorable phrase yourself. The backend checks the passphrase
format when it starts. An invalid value prevents startup, so correct
`ADMIN_SECRET` in the service's **Environment** page if deployment fails. Use
an Oxbow app version that supports passphrases before trying to unlock a Render
project. Existing saved hexadecimal and base64 credentials still work.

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
