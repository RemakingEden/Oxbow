#!/usr/bin/env bash
set -euo pipefail

# Render's disk is mounted after the image is built. Give its root to the
# unprivileged API and worker before either process opens a photo.
mkdir -p /app/data/photos/staging /app/data/photos/originals /app/data/photos/stabilised
chown node:node /app/data/photos /app/data/photos/staging /app/data/photos/originals /app/data/photos/stabilised

pids=()
stop() {
  trap - TERM INT
  for pid in "${pids[@]}"; do kill -TERM "$pid" 2>/dev/null || true; done
  for pid in "${pids[@]}"; do wait "$pid" 2>/dev/null || true; done
}
trap 'stop; exit 0' TERM INT

setpriv --reuid=node --regid=node --init-groups node dist/server.js &
pids+=("$!")
if [[ "${STABILISATION_ENABLED:-false}" == true ]]; then
  echo 'Starting stabilisation worker'
  setpriv --reuid=node --regid=node --init-groups node dist/stabilisation/worker.js &
  pids+=("$!")
fi

if wait -n "${pids[@]}"; then status=0; else status=$?; fi
stop
if (( status == 0 )); then exit 1; else exit "$status"; fi
