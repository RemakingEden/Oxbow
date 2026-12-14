# Self-host a project with Docker

Each Oxbow project runs its own API, PostgreSQL database, and photo storage. You need Docker Compose and a server. This local setup is intended for you and people you trust on a private network. It has no nudity check or public-edge rate limiting. Use the [AWS deployment guide](../backend/README.md#deploy-a-project-on-aws) for the supplied public-facing setup.

## Start a project

These steps use Docker volumes. If you want a single host `config` folder for
settings, database, and images, follow [Keep project data in one host
folder](#keep-project-data-in-one-host-folder) instead, before starting the
project for the first time.

1. Clone this repository and copy the example environment file:

   ```sh
   git clone https://github.com/RemakingEden/oxbow.git
   cd oxbow
   cp .env.example .env
   ```

2. Run `openssl rand -hex 32` **twice**. Put one result in `POSTGRES_PASSWORD` and the other in `ADMIN_SECRET` in `.env`. Set `PROJECT_NAME` and give `COMPOSE_PROJECT_NAME` a unique, permanent slug such as `my-nature-project`. If updating an existing installation, keep its current Compose project name so Docker continues to use the same volumes.

3. Start the project and check that the API answers locally:

   ```sh
   docker compose up --build -d api database
   curl http://127.0.0.1:3000/api/v1/project
   ```

   For optional photo alignment, see the [backend guide](../backend/README.md#run-locally-with-docker-compose) to start the worker.

## Run more than one project on the same host

Give each project its own environment file, permanent `COMPOSE_PROJECT_NAME`,
`API_PORT`, and two independently generated secrets. Compose uses the project
name to keep its containers and data volumes separate; the ports must differ so
both APIs can listen on the same host. For example, from the repository root:

```sh
cp .env.example .env.meadow
cp .env.example .env.woodland
```

Edit `.env.meadow` to set `COMPOSE_PROJECT_NAME=meadow`, `API_PORT=3001`, and
`PROJECT_NAME=Meadow`. Edit `.env.woodland` to set
`COMPOSE_PROJECT_NAME=woodland`, `API_PORT=3002`, and
`PROJECT_NAME=Woodland`. Run `openssl rand -hex 32` twice **for each file** and
put distinct results in its `POSTGRES_PASSWORD` and `ADMIN_SECRET`. Then start
and check each project:

```sh
docker compose --env-file .env.meadow up --build -d api database
docker compose --env-file .env.woodland up --build -d api database
curl http://127.0.0.1:3001/api/v1/project
curl http://127.0.0.1:3002/api/v1/project
```

Use `--env-file .env.meadow` or `--env-file .env.woodland` on later Compose
commands so they target the intended project. Keep each file and its Compose
project name when upgrading: changing the name points Compose at different
volumes. For backups, set `COMPOSE_PROJECT_NAME` and `PROJECT_ENV_FILE` to the
matching project as shown in the [backup guide](operations/backup-restore.md).
If you add HTTPS, give each project its own hostname and proxy it to its own
local API port.

## Keep project data in one host folder

The default Compose setup uses Docker volumes, which survive ordinary container
stops, removals, and recreation. For a visible folder that contains everything
needed for a project, use the optional `compose.bind-mounts.yaml` file **from
the first start**. Its layout follows the idea of [LinuxServer.io's persistent
`/config` mapping](https://docs.linuxserver.io/images/docker-homeassistant/),
but Oxbow keeps the environment file on the host rather than mounting it into
a container:

```text
~/oxbow/meadow/config/
├── .env       # project settings and secrets
├── db/        # PostgreSQL data
└── images/    # uploaded and processed photos
```

Prepare a new project:

```sh
git clone https://github.com/RemakingEden/oxbow.git
cd oxbow
project_config_dir="$HOME/oxbow/meadow/config"
mkdir -p "$project_config_dir/db" "$project_config_dir/images"
cp .env.example "$project_config_dir/.env"
printf '\nOXBOW_CONFIG_DIR=%s\n' "$project_config_dir" >> "$project_config_dir/.env"
```

Edit `config/.env` as in [Start a project](#start-a-project): set a permanent
`COMPOSE_PROJECT_NAME`, `PROJECT_NAME`, a free `API_PORT`, and independently
generated `POSTGRES_PASSWORD` and `ADMIN_SECRET`. `OXBOW_CONFIG_DIR` must be
the absolute host path of this project's `config` folder. On Linux, give the
new `images` directory to the API's UID and group (`1000:1000`); PostgreSQL
sets up ownership of the new `db` directory on first start:

```sh
sudo chown 1000:1000 "$project_config_dir/images"
```

Start the project with both Compose files:

```sh
docker compose -f compose.yaml -f compose.bind-mounts.yaml \
  --env-file "$project_config_dir/.env" up --build -d api database
```

Use the same two Compose files and environment file for later `up`, `down`,
and `config` commands. The folder remains on the host after `down`, and the
same project starts with its existing database and photos when brought back
up. Give every project a separate `config` folder and API port.

Do not switch an existing project from Docker volumes to these empty folders:
it would appear to have lost its data. Make a [project backup and restore it
into a fresh project](operations/backup-restore.md) to change storage layouts.
To copy a `config` folder as a complete backup, stop its containers first so
PostgreSQL and photo writes are consistent. For an online project, use the
[backup command](operations/backup-restore.md#create-a-backup) to make a
consistent snapshot in `config/backups/`:

```sh
mkdir -p "$project_config_dir/backups"
COMPOSE_FILE=compose.yaml:compose.bind-mounts.yaml \
  COMPOSE_PROJECT_NAME=meadow \
  PROJECT_ENV_FILE="$project_config_dir/.env" \
  ./scripts/backup-project "$project_config_dir/backups/snapshot-$(date +%Y%m%d-%H%M%S)"
```

Copy the completed snapshot and `.env` to independent storage. Do not rely on
a copy of the live `db/` directory as a backup. Protect `.env`: it contains
the database password and administrator secret.

## Add HTTPS and join the app

If trusted users need access through a domain, point it at the server and put HTTPS in front of the API. For Caddy running on the same host, a minimal site is:

```caddyfile
project.example.org {
    reverse_proxy 127.0.0.1:3000
}
```

Join `https://project.example.org` in Oxbow using **Projects → Join project**. To create spots while `ALLOW_VISITOR_SPOT_CREATION=false`, open that project's **Administrator access** screen and enter the `ADMIN_SECRET` from `.env`.

### Keep a local project private

For local testing, the app can join an HTTP project if you explicitly turn on **Allow insecure HTTP** on the Join project screen. An Android emulator reaches a backend on the host computer at `http://10.0.2.2:3000`. The example binds the API to `127.0.0.1` by default. For a phone on your local network, set `API_BIND_ADDRESS=0.0.0.0` in `.env`, run `docker compose up -d` again, and join `http://<server-lan-ip>:3000`. Restrict port 3000 to your trusted network with the host firewall. The switch starts off each time you join a project; saved HTTP projects continue to work afterward.

HTTP does not encrypt photos or administrator credentials in transit. **Do not expose a local HTTP backend directly to the wider internet.** For access away from home, use Tailscale or another trusted VPN so the backend remains on a private network. Use HTTPS for a public project. Only expose a backend publicly if you understand how to secure and operate it.

Keep the Docker volumes or the host `config` folder, including its `.env` file.
**Do not run `docker compose down -v`** on a project whose photos you need.
Follow the [backup and restore guide](operations/backup-restore.md) for durable
backups. The [backend guide](../backend/README.md) covers deployment and
operations in more detail.

For an AWS-hosted project with private S3 photos, use the [backend deployment guide](../backend/README.md). Its micro option keeps PostgreSQL on EC2; the Fargate option uses managed Aurora.
