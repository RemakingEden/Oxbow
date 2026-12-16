# Self-host a project with Docker

Each Oxbow project runs its own API, PostgreSQL database, and photo storage. You need Docker Compose and a server. This local setup is intended for you and people you trust on a private network. It has no nudity check or public-edge rate limiting. Use the [AWS deployment guide](../backend/README.md#deploy-a-project-on-aws) for the supplied public-facing setup.

## Start a project

Follow the [repository quick start](../README.md#deploy-a-local-backend).
It creates `config/.env`, `config/db/`, and `config/images/` in the checkout.
`config/.env` holds the project name, port, and secrets. `OXBOW_CONFIG_DIR`
points Compose to that folder and defaults to `./config`. The `config/` folder is
ignored by Git; keep it when updating the checkout.

Check the running API with `curl http://127.0.0.1:3000/api/v1/project`. For
optional photo alignment, see the [backend guide](../backend/README.md#run-locally-with-docker-compose)
to start the worker.

## Run more than one project on the same host

Give each project a separate `config` folder, a permanent
`COMPOSE_PROJECT_NAME`, a distinct `API_PORT`, and separate database and
administrator credentials. For example, from the repository root:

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
Run `openssl rand -hex 32` once **for each file** and put the result in its
`POSTGRES_PASSWORD`. Choose a different strong administrator password or
passphrase of at least eight characters for each `ADMIN_SECRET`. Then start and
check both:

```sh
docker compose --env-file projects/meadow/config/.env up --build -d api database
docker compose --env-file projects/woodland/config/.env up --build -d api database
curl http://127.0.0.1:3001/api/v1/project
curl http://127.0.0.1:3002/api/v1/project
```

Use the matching `--env-file` on later Compose commands. Set
`OXBOW_CONFIG_DIR` to an absolute path if the folder lives outside this
checkout. Keep each project's Compose name and path when upgrading. If the
API cannot write an `images/` folder, follow the [Linux permissions](#linux-photo-directory-permissions)
guidance below. For backups, set `COMPOSE_PROJECT_NAME` and `PROJECT_ENV_FILE` to the matching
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
of a new `db/` directory on first start.

### Linux photo directory permissions

The API runs as the non-root `node` user (UID and GID 1000 inside the
container). It needs write access to the bind-mounted `config/images`
directory. On many hosts it is already writable, so no ownership change is
needed. If uploads fail with a permission error on standard Docker Engine
without user namespace remapping, make that directory writable by UID 1000:

```sh
sudo chown 1000:1000 config/images
```

This changes ownership to UID 1000; it does not give the container root access.
With rootless Docker or user namespace remapping, container UID 1000 maps to a
different host UID. Use the correct mapped host UID or an appropriate ACL
instead of the command above. [Docker's UID mapping guide](https://docs.docker.com/engine/security/rootless/uid-gid-mapping/)
explains the mapping.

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

## Connect a phone on your local network

The local Compose setup listens on the server's network interfaces by default.
On a phone connected to the same trusted network, open **Projects → Join
project**, enter `http://<server-lan-ip>:3000`, and turn on **Allow insecure
HTTP**. Check `http://<server-lan-ip>:3000/api/v1/project` in a browser if you
need to confirm the address. Use the Docker host's LAN address; `127.0.0.1`
on a phone points to the phone itself. An Android emulator on the server uses
`http://10.0.2.2:3000`. The switch is off for each new join; saved HTTP
projects continue to work afterward.

If you created `config/.env` before this default changed, set
`API_BIND_ADDRESS=0.0.0.0` there and run
`docker compose --env-file config/.env up -d api database` to apply it.

Restrict port 3000 to trusted devices with the host firewall. HTTP does not
encrypt photos or administrator credentials in transit. **Do not expose a local
HTTP backend directly to the wider internet.** For access away from home, use
Tailscale or another trusted VPN, or add HTTPS.

## Add HTTPS for remote access

If trusted users need access through a domain, point it at the server and put
HTTPS in front of the API. For Caddy running on the same host, a minimal site
is:

```caddyfile
project.example.org {
    reverse_proxy 127.0.0.1:3000
}
```

Join `https://project.example.org` in Oxbow using **Projects → Join project**.
To create spots while `ALLOW_VISITOR_SPOT_CREATION=false`, open that project's
**Administrator access** screen and enter the `ADMIN_SECRET` from
`config/.env`.

Keep the host `config/` folder, including its `.env` file.
Follow the [backup and restore guide](operations/backup-restore.md) for durable
backups. The [backend guide](../backend/README.md) covers deployment and
operations in more detail.

For an AWS-hosted project with private S3 photos, use the [backend deployment guide](../backend/README.md). Its micro option keeps PostgreSQL on EC2; the Fargate option uses managed Aurora.
