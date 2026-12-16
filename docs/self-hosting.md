# Self-host a project with Docker

Each Oxbow project runs its own API, PostgreSQL database, and photo storage. You need Docker Compose and a server. This local setup is intended for you and people you trust on a private network. It has no nudity check or public-edge rate limiting. Use the [AWS deployment guide](../backend/README.md#deploy-a-project-on-aws) for the supplied public-facing setup.

## Start a project

1. Install Docker with Compose. Clone the repository and prepare a project folder:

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

Open `http://127.0.0.1:3000/api/v1/project` in a browser to check the project
name. The backend listens on this computer only by default. For phone access
on a trusted private network, see [local network access](#keep-a-local-project-private).

This setup creates `config/.env`, `config/db/`, and `config/images/` in the checkout.
`config/.env` holds the project name, port, and secrets. `OXBOW_CONFIG_DIR`
points Compose to that folder and defaults to `./config`. The `config/` folder is
ignored by Git; keep it when updating the checkout.

For optional photo alignment, see the [backend guide](../backend/README.md#run-locally-with-docker-compose)
to start the worker.

## Run more than one project on the same host

Give each project a separate `config` folder, a permanent
`COMPOSE_PROJECT_NAME`, a distinct `API_PORT`, and two independently generated
secrets. For example, from the repository root:

```sh
for project in meadow woodland; do
  mkdir -p "projects/$project/config/db" "projects/$project/config/images"
  cp .env.example "projects/$project/config/.env"
done
```

Edit `projects/meadow/config/.env` to set `COMPOSE_PROJECT_NAME=meadow`,
`API_PORT=3001`, `PROJECT_NAME=Meadow`, and
`OXBOW_CONFIG_DIR=./projects/meadow/config`. In
`projects/woodland/config/.env`, use `woodland`, `3002`, `Woodland`, and
`OXBOW_CONFIG_DIR=./projects/woodland/config`.
Run `openssl rand -hex 32` twice **for each file** and put distinct results in
its `POSTGRES_PASSWORD` and `ADMIN_SECRET`. Then start and check both:

```sh
docker compose --env-file projects/meadow/config/.env up --build -d api database
docker compose --env-file projects/woodland/config/.env up --build -d api database
curl http://127.0.0.1:3001/api/v1/project
curl http://127.0.0.1:3002/api/v1/project
```

Use the matching `--env-file` on later Compose commands. Set
`OXBOW_CONFIG_DIR` to an absolute path if the folder lives outside this
checkout. Keep each project's Compose name and path when upgrading. On Linux,
give each new `images/` folder to UID and group `1000:1000` before starting
its API. For
backups, set `COMPOSE_PROJECT_NAME` and `PROJECT_ENV_FILE` to the matching
project as in the [backup guide](operations/backup-restore.md). If you add
HTTPS, give each project its own hostname and proxy it to its own API port.

## Storage and backups

The local Compose setup uses one host folder per project. Its layout follows
the idea of [LinuxServer.io's persistent
`/config` mapping](https://docs.linuxserver.io/images/docker-homeassistant/),
but Oxbow keeps the environment file on the host rather than mounting it into
a container:

```text
config/
├── .env       # project settings and secrets
├── db/        # PostgreSQL data
└── images/    # uploaded and processed photos
```

To put it on another disk, use a path such as
`OXBOW_CONFIG_DIR=/mnt/oxbow/config` in that folder's `.env`, and pass
`--env-file /mnt/oxbow/config/.env` to Compose. This one setting controls
both the database and image mounts.

The folder remains on the host after
`docker compose --env-file config/.env down`. Starting the same project again
uses its existing database and photos. PostgreSQL sets ownership
of a new `db/` directory on first start. On Linux, give a new `images/`
directory to the API's UID and group before starting:

```sh
sudo chown 1000:1000 config/images
```

To copy a `config/` folder as a complete backup, stop its containers first so
PostgreSQL and photo writes are consistent. For a running project, use the
[backup command](operations/backup-restore.md#create-a-backup) to make a
consistent snapshot in `config/backups/`:

```sh
mkdir -p config/backups
COMPOSE_PROJECT_NAME=my-nature-project PROJECT_ENV_FILE=config/.env \
  ./scripts/backup-project "config/backups/snapshot-$(date +%Y%m%d-%H%M%S)"
```

Copy the completed snapshot and `.env` to independent storage. Do not rely on
a copy of the live `db/` directory as a backup. Protect `.env`: it contains
the database password and administrator secret.

If your project currently uses Docker named volumes, create a backup using its
old checkout **before upgrading**, then [restore it into a new `config/`
folder](operations/backup-restore.md#restore-into-a-fresh-project). The new
Compose file requires `OXBOW_CONFIG_DIR` and will refuse to start without it;
the old volumes remain intact until you deliberately remove them.

## Add HTTPS and join the app

If trusted users need access through a domain, point it at the server and put HTTPS in front of the API. For Caddy running on the same host, a minimal site is:

```caddyfile
project.example.org {
    reverse_proxy 127.0.0.1:3000
}
```

Join `https://project.example.org` in Oxbow using **Projects → Join project**. To create spots while `ALLOW_VISITOR_SPOT_CREATION=false`, open that project's **Administrator access** screen and enter the `ADMIN_SECRET` from `config/.env`.

### Keep a local project private

For local testing, the app can join an HTTP project if you explicitly turn on **Allow insecure HTTP** on the Join project screen. An Android emulator reaches a backend on the host computer at `http://10.0.2.2:3000`. The example binds the API to `127.0.0.1` by default. For a phone on your local network, set `API_BIND_ADDRESS=0.0.0.0` in `config/.env`, run `docker compose --env-file config/.env up -d api database` again, and join `http://<server-lan-ip>:3000`. Restrict port 3000 to your trusted network with the host firewall. The switch starts off each time you join a project; saved HTTP projects continue to work afterward.

HTTP does not encrypt photos or administrator credentials in transit. **Do not expose a local HTTP backend directly to the wider internet.** For access away from home, use Tailscale or another trusted VPN so the backend remains on a private network. Use HTTPS for a public project. Only expose a backend publicly if you understand how to secure and operate it.

Keep the host `config/` folder, including its `.env` file.
Follow the [backup and restore guide](operations/backup-restore.md) for durable
backups. The [backend guide](../backend/README.md) covers deployment and
operations in more detail.

For an AWS-hosted project with private S3 photos, use the [backend deployment guide](../backend/README.md). Its micro option keeps PostgreSQL on EC2; the Fargate option uses managed Aurora.
