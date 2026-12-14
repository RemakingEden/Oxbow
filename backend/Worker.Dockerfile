FROM node:24-bookworm-slim AS build
WORKDIR /app
COPY package*.json ./
RUN npm ci
COPY tsconfig.json ./
COPY src ./src
RUN npm run build && npm prune --omit=dev

FROM node:24-bookworm-slim
ENV NODE_ENV=production
ENV NODE_EXTRA_CA_CERTS=/app/certs/global-bundle.pem
WORKDIR /app
RUN apt-get update && apt-get install -y --no-install-recommends python3 python3-venv && rm -rf /var/lib/apt/lists/*
COPY stabilisation/requirements.txt /tmp/stabilisation-requirements.txt
RUN python3 -m venv /opt/rewilding-python && /opt/rewilding-python/bin/pip install --no-cache-dir -r /tmp/stabilisation-requirements.txt
COPY --from=build /app/node_modules ./node_modules
COPY --from=build /app/dist ./dist
COPY stabilisation/align.py ./stabilisation/align.py
COPY certs/global-bundle.pem ./certs/global-bundle.pem
COPY package.json ./
RUN useradd --uid 1001 --gid 1000 --no-create-home --shell /usr/sbin/nologin stabilisation
USER stabilisation
CMD ["node", "dist/stabilisation/worker.js"]
