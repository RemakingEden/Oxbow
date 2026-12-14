# Oxbow

**Same place, different time.**

> [!CAUTION]
> Oxbow is pre-release software. Expect bugs and potentially breaking changes to the app, API, and deployment setup. Back up project data before upgrading.

Oxbow helps projects photograph the same places over time while keeping ownership of their data. Each project runs its own backend and keeps uploaded photos and records on its own server; the software is free to self-host. On Android, an earlier photo helps line up the next one. Captures are saved on the phone before upload, and their originals remain there.

Download the [current Android ARM64 APK](https://github.com/RemakingEden/oxbow/releases/latest/download/oxbow-android-arm64.apk), browse [release history](https://github.com/RemakingEden/oxbow/releases), or add Oxbow to Obtainium for updates.

<a href="https://apps.obtainium.imranr.dev/redirect?r=obtainium%3A%2F%2Fapp%2F%257B%2522id%2522%253A%2522org.rewilding.rewilding_app%2522%252C%2522url%2522%253A%2522https%253A%252F%252Fgithub.com%252FRemakingEden%252Foxbow%2522%252C%2522author%2522%253A%2522RemakingEden%2522%252C%2522name%2522%253A%2522Oxbow%2522%257D"><img src="docs/assets/badge-obtainium.png" alt="Get it on Obtainium" width="200"></a>

## See it in action

Follow a photo spot through time, find it on the map, and join a project by URL.

<img src="docs/assets/showcase/beaver-bend.gif" alt="Beaver Bend photo spot showing six repeat photos, a time slider, and a formatted description" width="360">

| Find photo spots | Join a project |
| --- | --- |
| <img src="docs/assets/showcase/map.png" alt="Oxbow map with the Beaver Bend photo spot" width="230"> | <img src="docs/assets/showcase/project-setup.png" alt="Empty project screen with a URL field for joining a self-hosted project" width="230"> |

## Run it locally

Want to host a project in the cloud? The [backend deployment guide](backend/README.md#deploy-a-project-on-aws) covers AWS setup, costs, and backups.

Install Docker Compose, Flutter **3.47.9**, Java **17**, and the Android SDK. Run `flutter doctor` to check the Android toolchain. Start an Android emulator, then clone the repository and start a local project backend:

```sh
git clone https://github.com/RemakingEden/oxbow.git
cd oxbow
cp .env.example .env
```

In `.env`, replace `POSTGRES_PASSWORD` and `ADMIN_SECRET` with **different** values from two runs of `openssl rand -hex 32`. Set `PROJECT_NAME` and a unique, permanent `COMPOSE_PROJECT_NAME`, then run:

```sh
docker compose up --build -d
curl http://127.0.0.1:3000/api/v1/project
```

Run the Android app in the emulator:

```sh
cd app
flutter pub get
flutter run
```

In the app, open **Projects → Join project**, enter `http://10.0.2.2:3000`, and turn on **Allow insecure HTTP**. For a physical phone or hosted project, see the [self-hosting guide](docs/self-hosting.md) for private-network and HTTPS options.

If you already have a Docker Compose project, use the [Compose-to-AWS migration guide](docs/operations/compose-to-aws.md) to move its database and photos while preserving project and capture IDs.

The read-only [web viewer](web/README.md) can be hosted separately on any domain. A link with `projectUrl` opens a project's map; adding `spotId` opens its photo slider.

## Build and test

From `app/`, run the Flutter checks and make a debug APK:

```sh
flutter pub get --enforce-lockfile
dart format --output=none --set-exit-if-changed lib test integration_test
flutter analyze
flutter test
flutter build apk --debug
```

The debug APK is at `app/build/app/outputs/flutter-apk/app-debug.apk` relative to the repository root. Release signing and publication follow the [Android release guide](docs/android-releases.md).

For backend tests, install Node **24** and start a **disposable** PostgreSQL **16** database. Return to the repository root (`cd ..` after the Flutter commands), then run:

```sh
docker run -d --name oxbow-test-db \
  -e POSTGRES_PASSWORD=rewilding_test -e POSTGRES_DB=rewilding_test \
  -p 127.0.0.1:55439:5432 postgres:16-alpine
cd backend
npm ci
npm run format:check
npm run typecheck
npm run lint
npm test
npm run build
cd ..
docker rm -f oxbow-test-db
```

Run the web viewer and operator script tests from the repository root:

```sh
node --test web/test/*.test.mjs
python3 -m unittest discover -s scripts -p 'test_*.py'
```

## Work on Oxbow

See [CONTRIBUTING.md](CONTRIBUTING.md) for the feature → `development` → `main`
pull request and release flow, first contribution steps, and how to report
issues. The `development` branch will be created before feature contributions
open in the new repository.

The mobile app is Flutter/Dart in `app/lib/`; its tests are in `app/test/`. The backend is TypeScript in `backend/src/`, with tests beside the code. The HTTP contract is in [`api/openapi.yaml`](api/openapi.yaml). Start with the nearest feature and test, use the [repository map](docs/repository-map.md) to find its owner, follow the [code style guide](docs/code-style.md), and update the contract when API behavior changes.

For deployment and backups, use the [self-hosting](docs/self-hosting.md), [backend](backend/README.md), and [Android release](docs/android-releases.md) guides.

## Licence

Oxbow's app, backend, and web viewer source code are licensed under the [GNU Affero General Public License v3.0](LICENSE) (`AGPL-3.0-only`). Distributors must provide the corresponding source to recipients; operators who let users access a modified backend over a network must offer those users its corresponding source. Third-party assets keep their own terms; see the [asset credits](docs/assets/README.md).

Copyright © 2026 RemakingEden and contributors.
