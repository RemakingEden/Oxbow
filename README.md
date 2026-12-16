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

Render can host an Oxbow project backend with an HTTPS address, a database,
photo storage, and SIFT photo alignment. The guided setup starts at about
**$14.55/month**. Review the services and cost before deploying.

[![Deploy Oxbow project with photo alignment to Render](https://render.com/images/deploy-to-render-button.svg)](https://render.com/deploy?repo=https://github.com/RemakingEden/oxbow/tree/feat/render-one-click-deploy)

See the [Render deployment guide](docs/render-deployment.md) for setup,
passwords, costs, backups, and updates. The [AWS deployment guide](backend/README.md#deploy-a-project-on-aws)
covers another hosting option.

### Deploy a local backend

Run a project backend on your own computer with Docker Compose. The
[local deployment guide](docs/self-hosting.md#start-a-project) covers setup,
phone access on a private network, photo alignment, and backups.

## Contribute

See [CONTRIBUTING.md](CONTRIBUTING.md) for developer setup, tests, and the feature → `development` → `main` pull request flow.

## Licence

Oxbow's app, backend, and web viewer source code are licensed under the [GNU Affero General Public License v3.0](LICENSE) (`AGPL-3.0-only`). Distributors must provide the corresponding source to recipients; operators who let users access a modified backend over a network must offer those users its corresponding source. Third-party assets keep their own terms; see the [asset credits](docs/assets/README.md).

Copyright © 2026 RemakingEden and contributors.
