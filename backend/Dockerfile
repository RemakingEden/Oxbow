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
COPY --from=build --chown=node:node /app/node_modules ./node_modules
COPY --from=build --chown=node:node /app/dist ./dist
COPY --chown=node:node migrations ./migrations
COPY --chown=node:node certs/global-bundle.pem ./certs/global-bundle.pem
COPY package.json ./
RUN mkdir -p /app/data/photos && chown -R node:node /app/data
USER node
EXPOSE 3000
CMD ["node", "dist/server.js"]
