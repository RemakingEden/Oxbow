# Self-host a project with Docker

Each Oxbow project runs its own API, PostgreSQL database, and photo storage. You need Docker Compose and a server. This local setup is intended for you and people you trust on a private network. It has no nudity check or public-edge rate limiting. Use the [AWS deployment guide](../backend/README.md#deploy-a-project-on-aws) for the supplied public-facing setup.

## Start a project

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

Keep the Docker volumes and your `.env` file. **Do not run `docker compose down -v`** on a project whose photos you need. Follow the [backup and restore guide](operations/backup-restore.md) for durable backups. The [backend guide](../backend/README.md) covers deployment and operations in more detail.

For an AWS-hosted project with private S3 photos, use the [backend deployment guide](../backend/README.md). Its micro option keeps PostgreSQL on EC2; the Fargate option uses managed Aurora.
