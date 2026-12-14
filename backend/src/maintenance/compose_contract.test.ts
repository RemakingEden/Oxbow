import assert from "node:assert/strict";
import { test } from "node:test";
import { verifyComposeContract } from "./compose_contract.js";
import { MaintenanceFailure } from "./project_inventory.js";

function deployment() {
  const environment = {
    DATABASE_URL: "postgres://rewilding:private@database:5432/rewilding",
    PHOTO_DIRECTORY: "/app/data/photos",
    ADMIN_SECRET: "a".repeat(64),
    PROJECT_NAME: "Meadow",
    ALLOW_VISITOR_SPOT_CREATION: "false",
    MAP_TILE_URL: "https://tile.openstreetmap.org/{z}/{x}/{y}.png",
    MAP_ATTRIBUTION: "OSM",
    STABILISATION_ENABLED: "false",
    STABILISATION_METHODS: "sift_similarity",
    STABILISATION_DEFAULT: "original",
  };
  const volumes = [
    {
      type: "volume",
      source: "photos",
      target: "/app/data/photos",
      read_only: false,
    },
  ];
  return {
    services: {
      api: {
        environment: { ...environment },
        volumes: structuredClone(volumes),
        networks: { default: {} },
      },
      backup: {
        environment: { ...environment },
        volumes: [{ ...volumes[0]!, read_only: true }],
        networks: { default: {} },
      },
      restore: {
        environment: { ...environment },
        volumes: structuredClone(volumes),
        networks: { default: {} },
      },
      "stabilisation-worker": {
        environment: {
          DATABASE_URL: environment.DATABASE_URL,
          PHOTO_DIRECTORY: environment.PHOTO_DIRECTORY,
          STABILISATION_ENABLED: environment.STABILISATION_ENABLED,
          STABILISATION_METHODS: environment.STABILISATION_METHODS,
          STABILISATION_DEFAULT: environment.STABILISATION_DEFAULT,
        },
        volumes: structuredClone(volumes),
        networks: { default: {} },
      },
      database: {
        image: "postgres:16-alpine",
        environment: {
          POSTGRES_USER: "rewilding",
          POSTGRES_DB: "rewilding",
          POSTGRES_PASSWORD: "private",
        },
      },
    },
    volumes: { photos: { name: "meadow_photos" } },
  };
}
test("effective Compose settings reject API-only photo and public configuration overrides", () => {
  const bind = deployment();
  bind.services.api.volumes[0] = {
    type: "bind",
    source: "/srv/different-photos",
    target: "/app/data/photos",
    read_only: false,
  };
  assert.throws(() => verifyComposeContract(bind));
  const name = deployment();
  name.services.api.environment.PROJECT_NAME = "Other";
  assert.throws(() => verifyComposeContract(name));
  const database = deployment();
  for (const service of [
    database.services.api,
    database.services.backup,
    database.services.restore,
  ])
    service.environment.DATABASE_URL =
      "postgres://rewilding:private@external:5432/rewilding";
  assert.throws(() => verifyComposeContract(database));
  const nested = deployment();
  nested.services.api.volumes.push({
    type: "bind",
    source: "/srv/originals",
    target: "/app/data/photos/originals",
    read_only: false,
  });
  assert.throws(() => verifyComposeContract(nested));
  const worker = deployment();
  worker.services["stabilisation-worker"].environment.STABILISATION_ENABLED =
    "true";
  assert.throws(() => verifyComposeContract(worker));
});
test("matching standard mounts and deliberately shared bind overrides are accepted", () => {
  const normal = deployment();
  verifyComposeContract(normal);
  for (const [service, readonly] of [
    [normal.services.api, false],
    [normal.services.backup, true],
    [normal.services.restore, false],
    [normal.services["stabilisation-worker"], false],
  ] as const)
    service.volumes = [
      {
        type: "bind",
        source: "/srv/photos",
        target: "/app/data/photos",
        read_only: readonly,
      },
    ];
  verifyComposeContract(normal);
});
test("malformed Compose output fails at the input boundary", () => {
  for (const invalid of [
    null,
    [],
    { services: [] },
    { ...deployment(), services: { ...deployment().services, api: 42 } },
    { ...deployment(), volumes: { photos: null } },
  ]) {
    assert.throws(() => verifyComposeContract(invalid), MaintenanceFailure);
  }
});
