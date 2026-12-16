#!/bin/bash
# Run through scripts/deploy-aws-micro-project; values are exported by that command.
set -euo pipefail
umask 077

install -d -m 0700 /etc/arta /srv/arta
if ! swapon --show | grep -q /swapfile; then
  if [ ! -f /swapfile ]; then
    fallocate -l 1G /swapfile
    chmod 600 /swapfile
    mkswap /swapfile >/dev/null
  fi
  swapon /swapfile
  if ! grep -q '^/swapfile ' /etc/fstab; then
    echo '/swapfile none swap sw 0 0' >> /etc/fstab
  fi
fi

database_environment="/etc/arta/${PROJECT_SLUG}-db.env"
if [ ! -f "$database_environment" ]; then
  printf 'POSTGRES_PASSWORD=%s\nPOSTGRES_USER=rewilding\nPOSTGRES_DB=%s\n' \
    "$(openssl rand -hex 32)" "$ACTIVE_DB_NAME" > "$database_environment"
fi
source "$database_environment"
if [ "$POSTGRES_DB" != "$ACTIVE_DB_NAME" ] && [ -z "$EXPECTED_INSTALLATION_ID" ]; then
  echo 'Changing the active database requires its expected installation ID' >&2
  exit 1
fi

network="$PROJECT_SLUG"
docker network inspect "$network" >/dev/null 2>&1 || docker network create "$network" >/dev/null
docker pull --platform linux/arm64 postgres:16-alpine >/dev/null
if ! docker container inspect "${PROJECT_SLUG}-db" >/dev/null 2>&1; then
  docker run -d --name "${PROJECT_SLUG}-db" --restart unless-stopped \
    --network "$network" --env-file "$database_environment" \
    -v "${PROJECT_SLUG}-db:/var/lib/postgresql/data" postgres:16-alpine \
    -c shared_buffers=32MB -c max_connections=30 -c work_mem=4MB >/dev/null
fi
for attempt in $(seq 1 30); do
  if docker exec "${PROJECT_SLUG}-db" pg_isready -U rewilding -d "$ACTIVE_DB_NAME" >/dev/null 2>&1; then
    break
  fi
  sleep 2
done
docker exec "${PROJECT_SLUG}-db" pg_isready -U rewilding -d "$ACTIVE_DB_NAME" >/dev/null
if [ -n "$EXPECTED_INSTALLATION_ID" ]; then
  actual_installation_id=$(docker exec "${PROJECT_SLUG}-db" psql -U rewilding \
    -d "$ACTIVE_DB_NAME" -Atqc 'SELECT id FROM installation WHERE singleton = true')
  if [ "$actual_installation_id" != "$EXPECTED_INSTALLATION_ID" ]; then
    echo 'Existing project installation ID does not match; deployment stopped' >&2
    exit 1
  fi
fi

administrator_secret=$(aws secretsmanager get-secret-value --region "$AWS_REGION" \
  --secret-id "$ADMIN_SECRET_NAME" --query SecretString --output text)
if [[ ! "$administrator_secret" =~ ^[a-fA-F0-9]{64}$ ]]; then
  echo 'Administrator secret has an unexpected format' >&2
  exit 1
fi
cat > "/etc/arta/${PROJECT_SLUG}-api.env" <<EOF_API
DATABASE_URL=postgres://rewilding:${POSTGRES_PASSWORD}@${PROJECT_SLUG}-db:5432/${ACTIVE_DB_NAME}
PHOTO_STORAGE=s3
S3_BUCKET=${PHOTO_BUCKET_NAME}
AWS_REGION=${AWS_REGION}
ADMIN_SECRET=${administrator_secret}
PROJECT_NAME=${PROJECT_NAME}
ALLOW_VISITOR_SPOT_CREATION=${ALLOW_VISITOR_SPOT_CREATION}
MAP_TILE_URL=${MAP_TILE_URL}
MAP_ATTRIBUTION=${MAP_ATTRIBUTION}
STABILISATION_ENABLED=${STABILISATION_ENABLED}
STABILISATION_METHODS=${STABILISATION_METHODS}
STABILISATION_DEFAULT=${STABILISATION_DEFAULT}
STABILISATION_ONLY_DEFAULT=${STABILISATION_ONLY_DEFAULT}
PROJECT_DAILY_UPLOAD_COUNT=${PROJECT_DAILY_UPLOAD_COUNT}
PROJECT_DAILY_UPLOAD_BYTES=${PROJECT_DAILY_UPLOAD_BYTES}
SPOT_DAILY_UPLOAD_COUNT=${SPOT_DAILY_UPLOAD_COUNT}
SPOT_DAILY_UPLOAD_BYTES=${SPOT_DAILY_UPLOAD_BYTES}
SPOT_MIN_PUBLICATION_INTERVAL_SECONDS=${SPOT_MIN_PUBLICATION_INTERVAL_SECONDS}
SPOT_REMOVAL_DAYS=${SPOT_REMOVAL_DAYS}
NUDITY_CHECK_ENABLED=true
DISPLAY_IMAGE_COMPRESSION=false
UPLOAD_IMAGE_COMPRESSION=${UPLOAD_IMAGE_COMPRESSION}
UPLOAD_IMAGE_MAX_EDGE=${UPLOAD_IMAGE_MAX_EDGE}
UPLOAD_IMAGE_QUALITY=${UPLOAD_IMAGE_QUALITY}
UPLOAD_IMAGE_MAX_BYTES=${UPLOAD_IMAGE_MAX_BYTES}
DATABASE_TIMEOUT_MS=45000
EOF_API
cat > "/etc/arta/${PROJECT_SLUG}-worker.env" <<EOF_WORKER
DATABASE_URL=postgres://rewilding:${POSTGRES_PASSWORD}@${PROJECT_SLUG}-db:5432/${ACTIVE_DB_NAME}
PHOTO_STORAGE=s3
S3_BUCKET=${PHOTO_BUCKET_NAME}
AWS_REGION=${AWS_REGION}
STABILISATION_ENABLED=${STABILISATION_ENABLED}
STABILISATION_METHODS=${STABILISATION_METHODS}
STABILISATION_DEFAULT=${STABILISATION_DEFAULT}
STABILISATION_ONLY_DEFAULT=${STABILISATION_ONLY_DEFAULT}
EOF_WORKER
chmod 600 "/etc/arta/${PROJECT_SLUG}-api.env" "/etc/arta/${PROJECT_SLUG}-worker.env"
unset administrator_secret POSTGRES_PASSWORD

registry="${API_IMAGE_URI%%/*}"
aws ecr get-login-password --region "$AWS_REGION" | docker login --username AWS \
  --password-stdin "$registry" >/dev/null
docker pull --platform linux/arm64 "$API_IMAGE_URI" >/dev/null
if [ "$STABILISATION_ENABLED" = true ]; then
  docker pull --platform linux/arm64 "$WORKER_IMAGE_URI" >/dev/null
fi

if docker container inspect "${PROJECT_SLUG}-worker" >/dev/null 2>&1; then
  if [ "$(docker inspect -f '{{.State.Running}}' "${PROJECT_SLUG}-worker")" = true ]; then
    docker stop -t 120 "${PROJECT_SLUG}-worker" >/dev/null
  fi
  docker rm "${PROJECT_SLUG}-worker" >/dev/null
fi
if docker container inspect "${PROJECT_SLUG}-api" >/dev/null 2>&1; then
  if [ "$(docker inspect -f '{{.State.Running}}' "${PROJECT_SLUG}-api")" = true ]; then
    docker stop -t 30 "${PROJECT_SLUG}-api" >/dev/null
  fi
  docker rm "${PROJECT_SLUG}-api" >/dev/null
fi
docker run -d --name "${PROJECT_SLUG}-api" --restart unless-stopped \
  --network "$network" --env-file "/etc/arta/${PROJECT_SLUG}-api.env" \
  -p 127.0.0.1:3000:3000 "$API_IMAGE_URI" >/dev/null
for attempt in $(seq 1 45); do
  if curl -fsS http://127.0.0.1:3000/health/ready >/dev/null 2>&1; then
    break
  fi
  sleep 2
done
curl -fsS http://127.0.0.1:3000/health/ready >/dev/null
if [ "$STABILISATION_ENABLED" = true ]; then
  docker run -d --name "${PROJECT_SLUG}-worker" --restart unless-stopped \
    --network "$network" --env-file "/etc/arta/${PROJECT_SLUG}-worker.env" \
    "$WORKER_IMAGE_URI" >/dev/null
fi

cat > "/etc/arta/${PROJECT_SLUG}.Caddyfile" <<EOF_CADDY
${PROJECT_DOMAIN} {
  log {
    output file /data/access.log {
      roll_size 10MiB
      roll_keep 2
      roll_keep_for 72h
    }
    format json
  }
  reverse_proxy ${PROJECT_SLUG}-api:3000
}
EOF_CADDY
docker pull --platform linux/arm64 caddy:2 >/dev/null
if docker container inspect "${PROJECT_SLUG}-proxy" >/dev/null 2>&1; then
  if [ "$(docker inspect -f '{{.State.Running}}' "${PROJECT_SLUG}-proxy")" = true ]; then
    docker stop -t 10 "${PROJECT_SLUG}-proxy" >/dev/null
  fi
  docker rm "${PROJECT_SLUG}-proxy" >/dev/null
fi
docker run -d --name "${PROJECT_SLUG}-proxy" --restart unless-stopped \
  --network "$network" -p 80:80 -p 443:443 \
  -v "/etc/arta/${PROJECT_SLUG}.Caddyfile:/etc/caddy/Caddyfile:ro" \
  -v "${PROJECT_SLUG}-caddy-data:/data" \
  -v "${PROJECT_SLUG}-caddy-config:/config" caddy:2 >/dev/null

cat > "/usr/local/sbin/${PROJECT_SLUG}-db-backup" <<EOF_BACKUP
#!/bin/bash
set -euo pipefail
backup_file=\$(mktemp /srv/arta/db-backup.XXXXXX)
trap 'rm -f "\$backup_file"' EXIT
docker exec ${PROJECT_SLUG}-db pg_dump -U rewilding -d ${ACTIVE_DB_NAME} -Fc > "\$backup_file"
test -s "\$backup_file"
backup_key="db/\$(date -u +%Y-%m-%dT%H-%M-%SZ).dump"
aws s3 cp "\$backup_file" "s3://${BACKUP_BUCKET_NAME}/\$backup_key" --region ${AWS_REGION} --sse AES256 --only-show-errors
local_bytes=\$(stat -c %s "\$backup_file")
remote_bytes=\$(aws s3api head-object --region ${AWS_REGION} --bucket ${BACKUP_BUCKET_NAME} --key "\$backup_key" --query ContentLength --output text)
test "\$local_bytes" = "\$remote_bytes"
printf 'Backed up %s bytes to %s\\n' "\$local_bytes" "\$backup_key"
EOF_BACKUP
chmod 0700 "/usr/local/sbin/${PROJECT_SLUG}-db-backup"
cat > "/etc/systemd/system/${PROJECT_SLUG}-db-backup.service" <<EOF_SERVICE
[Unit]
Description=Back up ${PROJECT_SLUG} PostgreSQL to S3
Requires=docker.service
After=docker.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/${PROJECT_SLUG}-db-backup
EOF_SERVICE
cat > "/etc/systemd/system/${PROJECT_SLUG}-db-backup.timer" <<EOF_TIMER
[Unit]
Description=Daily ${PROJECT_SLUG} PostgreSQL backup

[Timer]
OnCalendar=*-*-* 03:30:00 UTC
Persistent=true
Unit=${PROJECT_SLUG}-db-backup.service

[Install]
WantedBy=timers.target
EOF_TIMER
systemctl daemon-reload
systemctl enable --now "${PROJECT_SLUG}-db-backup.timer" >/dev/null
systemctl start "${PROJECT_SLUG}-db-backup.service"
printf 'Deployment ready; backup verified for %s\n' "$PROJECT_SLUG"
