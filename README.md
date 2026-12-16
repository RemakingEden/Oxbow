# Oxbow

**Same place, different time.**

> [!CAUTION]
> Oxbow is pre-release software. Expect bugs and potentially breaking changes to the app, API, and deployment setup. Back up project data before upgrading.

Oxbow helps projects photograph the same places over time while keeping ownership of their data. Each project runs its own backend and keeps uploaded photos and records on its own server; the software is free to self-host. On Android, an earlier photo helps line up the next one. Captures are saved on the phone before upload, and their originals remain there.

Download the [current Android ARM64 APK](https://github.com/RemakingEden/oxbow/releases/latest/download/oxbow-android-arm64.apk), browse [release history](https://github.com/RemakingEden/oxbow/releases), or add Oxbow to Obtainium for updates.

<a href="https://apps.obtainium.imranr.dev/redirect?r=obtainium%3A%2F%2Fapp%2F%257B%2522id%2522%253A%2522org.rewilding.rewilding_app%2522%252C%2522url%2522%253A%2522https%253A%252F%252Fgithub.com%252FRemakingEden%252Foxbow%2522%252C%2522author%2522%253A%2522RemakingEden%2522%252C%2522name%2522%253A%2522Oxbow%2522%257D"><img src="docs/assets/badge-obtainium.png" alt="Get it on Obtainium" width="200"></a>

## See it in action

<p align="center">
  <img src="docs/assets/showcase/map.png" alt="Oxbow map with the Beaver Bend photo spot" width="250">
  <img src="docs/assets/showcase/beaver-bend.gif" alt="Beaver Bend spot with SIFT aligned photos blending smoothly while the time slider moves" width="250">
  <img src="docs/assets/showcase/project-setup.png" alt="Project screen with a URL field for joining a self-hosted project" width="250">
</p>

## Deploy a project backend

Choose a Render setup for one small project with trusted participants. Both
include an HTTPS address, a PostgreSQL database, a 5 GB photo disk, and smaller
uploads from current Android clients. Prices are approximate US dollars per
month, based on [Render's current prices](https://render.com/pricing); extra
storage and bandwidth cost more.

| Setup | Monthly starting cost | Photo alignment |
| --- | ---: | --- |
| Basic | About $15 | Off |
| With alignment | About $33 | SIFT alignment on |

**Basic — about $15/month**

[![Deploy basic Oxbow project to Render](https://render.com/images/deploy-to-render-button.svg)](https://render.com/deploy?repo=https://github.com/RemakingEden/oxbow&path=deploy/render/basic.yaml)

**With photo alignment — about $33/month**

[![Deploy aligned Oxbow project to Render](https://render.com/images/deploy-to-render-button.svg)](https://render.com/deploy?repo=https://github.com/RemakingEden/oxbow&path=deploy/render/alignment.yaml)

Sign in to Render, check that **Blueprint Path** matches the option you chose,
enter your project name and `ADMIN_SECRET`, review the paid services, and select **Deploy
Blueprint**. When the deploy finishes, copy the API service's HTTPS
`onrender.com` address. In Oxbow, open **Projects → Join project** and enter
that address. For `ADMIN_SECRET`, use a password manager to generate at least four
random lowercase words separated by single spaces. Type the same passphrase
into the app's **Administrator access** screen. Keep it private; anyone with it
can administer this project. Render asks for it during the initial deployment.

The currently published Android APK needs an update before it can accept a
passphrase. Until that app update is released, use this setup for testing only.

Render keeps daily photo disk snapshots for seven days and paid PostgreSQL
recovery for a limited period; keep independent backups for data you cannot
replace. The photo disk can be increased later. The [Render deployment notes](docs/render-deployment.md)
explain costs, backups, and updating a project. The [AWS deployment guide](backend/README.md#deploy-a-project-on-aws)
is another public hosting option.

## Run a project backend locally

Install Docker with Compose to run a project backend on your computer. Its
settings, database, and photos live together in one `config/` folder.

1. Clone the repository and prepare the project folder:

   ```sh
   git clone https://github.com/RemakingEden/oxbow.git
   cd oxbow
   mkdir -p config/db config/images
   cp .env.example config/.env
   ```

2. Run `openssl rand -hex 32` twice. In `config/.env`, use one result for
   `POSTGRES_PASSWORD` and the other for `ADMIN_SECRET`. Set `PROJECT_NAME`
   and a unique, permanent `COMPOSE_PROJECT_NAME`. On Linux, run
   `sudo chown 1000:1000 config/images` so the API can write photos.

3. Start the backend:

   ```sh
   docker compose --env-file config/.env up --build -d api database
   ```

Open `http://127.0.0.1:3000/api/v1/project` in a browser to see your project name. The backend listens on this computer only by default. For phone access on a trusted private network, see [local network access](docs/self-hosting.md#keep-a-local-project-private).

Keep the `config/` folder when updating. The [self-hosting guide](docs/self-hosting.md)
covers backups, multiple projects, and Linux folder permissions; the [backend
guide](backend/README.md) covers optional photo alignment and other settings.

> [!TIP]
> Need a project people can reach over the internet? The [AWS deployment guide](backend/README.md#deploy-a-project-on-aws) covers setup, costs, and backups.

## Contribute

See [CONTRIBUTING.md](CONTRIBUTING.md) for developer setup, tests, and the feature → `development` → `main` pull request flow.

## Licence

Oxbow's app, backend, and web viewer source code are licensed under the [GNU Affero General Public License v3.0](LICENSE) (`AGPL-3.0-only`). Distributors must provide the corresponding source to recipients; operators who let users access a modified backend over a network must offer those users its corresponding source. Third-party assets keep their own terms; see the [asset credits](docs/assets/README.md).

Copyright © 2026 RemakingEden and contributors.
