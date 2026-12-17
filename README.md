# Oxbow

**Same place, different time.**

> [!CAUTION]
> Oxbow is pre-release software. Expect bugs and potentially breaking changes to the app, API, and deployment setup. Back up project data before upgrading.

Oxbow helps projects photograph the same places over time while keeping ownership of their data. Each project runs its own backend and keeps uploaded photos and records on its own server; the software is free to self-host. On Android, an earlier photo helps line up the next one. Captures are saved on the phone before upload, and their originals remain there.

Download the [Android ARM64 APK](https://github.com/RemakingEden/oxbow/releases/latest/download/oxbow-android-arm64.apk), browse [release history](https://github.com/RemakingEden/oxbow/releases), or add Oxbow to Obtainium for updates.

<a href="https://apps.obtainium.imranr.dev/redirect?r=obtainium%3A%2F%2Fapp%2F%257B%2522id%2522%253A%2522com.oxbowapp.oxbow%2522%252C%2522url%2522%253A%2522https%253A%252F%252Fgithub.com%252FRemakingEden%252Foxbow%2522%252C%2522author%2522%253A%2522RemakingEden%2522%252C%2522name%2522%253A%2522Oxbow%2522%257D"><img src="docs/assets/badge-obtainium.png" alt="Get it on Obtainium" width="200"></a>

## See it in action

<p align="center">
  <img src="docs/assets/showcase/map.png" alt="Oxbow map with the Beaver Bend photo spot" width="250">
  <img src="docs/assets/showcase/beaver-bend.gif" alt="Beaver Bend spot with SIFT aligned photos blending smoothly while the time slider moves" width="250">
  <img src="docs/assets/showcase/project-setup.png" alt="Project screen with a URL field for joining a self-hosted project" width="250">
</p>

## Deploy a project backend

Render can host an Oxbow project backend with an HTTPS address, a database,
photo storage, and SIFT photo alignment. The guided setup starts at about
**$14.55/month**. Its 512 MB service runs both the API and SIFT, with less
headroom than the larger AWS deployment. It may slow down or restart when many
people use the project at once. Review the services and cost before deploying.

[![Deploy Oxbow project with photo alignment to Render](https://render.com/images/deploy-to-render-button.svg)](https://render.com/deploy?repo=https://github.com/RemakingEden/oxbow)

See the [Render deployment guide](docs/render-deployment.md) for setup,
passwords, costs, backups, and updates. The [AWS deployment guide](backend/README.md#deploy-a-project-on-aws)
covers more substantial hosting options, but takes more setup. A larger project
may need a custom deployment sized for its workload.

### Deploy a local backend

Install Docker with Compose to run a project backend on your computer. Its
settings, database, and photos live together in one `config/` folder.

1. Clone the repository and prepare the project folder:

   ```sh
   git clone https://github.com/RemakingEden/oxbow.git
   cd oxbow
   mkdir -p config/db config/images
   cp .env.example config/.env
   ```

2. Run `openssl rand -hex 32` once and put the result in `POSTGRES_PASSWORD`
   in `config/.env`. Choose a strong, unique administrator password of at
   least eight characters for `ADMIN_SECRET`; a longer passphrase works too.
   Set `PROJECT_NAME` and a unique, permanent `COMPOSE_PROJECT_NAME`. Put the
   password in single quotes in `config/.env` if it contains spaces, `#`, or
   `$`; escape any apostrophe as `\'`.

3. Start the backend:

   ```sh
   docker compose --env-file config/.env up --build -d api database
   ```

Open `http://127.0.0.1:3000/api/v1/project` on the server to check your project
name. Other devices on the same trusted network can join
`http://<server-lan-ip>:3000` in Oxbow by turning on **Allow insecure HTTP**
on the Join project screen. Keep port 3000 off the public internet; see
[local network access](docs/self-hosting.md#connect-a-phone-on-your-local-network).

Keep the `config/` folder when updating. The [self-hosting guide](docs/self-hosting.md)
covers backups, multiple projects, and Linux folder permissions; the [backend
guide](backend/README.md) covers optional photo alignment and other settings.

## Contribute

See [CONTRIBUTING.md](CONTRIBUTING.md) for developer setup, tests, the normal release flow and [urgent hotfixes](CONTRIBUTING.md#hotfixes).

## Licence

Read the [Oxbow privacy policy](PRIVACY.md) for how the Android app handles
photos, location, project connections, and access credentials.

Oxbow's app, backend, and web viewer source code are licensed under the [GNU Affero General Public License v3.0](LICENSE) (`AGPL-3.0-only`). Distributors must provide the corresponding source to recipients; operators who let users access a modified backend over a network must offer those users its corresponding source. Third-party assets keep their own terms; see the [asset credits](docs/assets/README.md).

Copyright © 2026 RemakingEden and contributors.
