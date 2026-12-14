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

## Run a project backend locally

Install Docker with Compose to run a project backend on your computer. By
default, its database and photos stay in Docker volumes; the [self-hosting
guide](docs/self-hosting.md#keep-project-data-in-one-host-folder) also shows how
to store them in one host folder.

1. Clone the repository and copy the example settings:

   ```sh
   git clone https://github.com/RemakingEden/oxbow.git
   cd oxbow
   cp .env.example .env
   ```

2. Run `openssl rand -hex 32` twice. In `.env`, use one result for `POSTGRES_PASSWORD` and the other for `ADMIN_SECRET`. Set `PROJECT_NAME` and a unique, permanent `COMPOSE_PROJECT_NAME`.

3. Start the backend:

   ```sh
   docker compose up --build -d api database
   ```

Open `http://127.0.0.1:3000/api/v1/project` in a browser to see your project name. The backend listens on this computer only by default. For phone access on a trusted private network, see [local network access](docs/self-hosting.md#keep-a-local-project-private).

Keep `.env` and the Docker volumes when updating. The [self-hosting guide](docs/self-hosting.md) covers backups; the [backend guide](backend/README.md) covers optional photo alignment and other settings.

> [!TIP]
> Need a project people can reach over the internet? The [AWS deployment guide](backend/README.md#deploy-a-project-on-aws) covers setup, costs, and backups.

## Contribute

See [CONTRIBUTING.md](CONTRIBUTING.md) for developer setup, tests, and the feature → `development` → `main` pull request flow.

## Licence

Oxbow's app, backend, and web viewer source code are licensed under the [GNU Affero General Public License v3.0](LICENSE) (`AGPL-3.0-only`). Distributors must provide the corresponding source to recipients; operators who let users access a modified backend over a network must offer those users its corresponding source. Third-party assets keep their own terms; see the [asset credits](docs/assets/README.md).

Copyright © 2026 RemakingEden and contributors.
