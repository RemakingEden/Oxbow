FROM node:24-bookworm-slim AS build
WORKDIR /app
COPY package*.json ./
RUN npm ci
COPY tsconfig.json ./
COPY src ./src
RUN npm run build && npm prune --omit=dev

FROM node:24-bookworm-slim
ENV NODE_ENV=production
WORKDIR /app
RUN apt-get update && apt-get install -y --no-install-recommends python3 python3-venv tini && rm -rf /var/lib/apt/lists/*
COPY stabilisation/requirements.txt /tmp/stabilisation-requirements.txt
RUN python3 -m venv /opt/rewilding-python && /opt/rewilding-python/bin/pip install --no-cache-dir -r /tmp/stabilisation-requirements.txt
COPY --from=build --chown=node:node /app/node_modules ./node_modules
COPY --from=build --chown=node:node /app/dist ./dist
COPY --chown=node:node migrations ./migrations
COPY --chown=node:node stabilisation/align.py ./stabilisation/align.py
COPY --chown=node:node package.json ./
COPY render-start.sh /app/render-start.sh
RUN chmod 755 /app/render-start.sh && mkdir -p /app/data/photos
EXPOSE 3000
ENTRYPOINT ["tini", "--"]
CMD ["/app/render-start.sh"]
