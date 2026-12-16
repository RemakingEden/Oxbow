import assert from "node:assert/strict";
import { after, before, test } from "node:test";
import pg from "pg";
import { createApp } from "../app.js";
import { readConfig } from "../config.js";
import { migrate } from "../database.js";

const pool = new pg.Pool({
  connectionString:
    process.env.TEST_DATABASE_URL ??
    "postgres://postgres:rewilding_test@127.0.0.1:55439/rewilding_test",
});
const config = readConfig({
  DATABASE_URL: "postgres://not-disclosed",
  PROJECT_NAME: "Meadow Survey",
  MAP_TILE_URL: "https://tile.openstreetmap.org/{z}/{x}/{y}.png",
  MAP_ATTRIBUTION: "© OpenStreetMap contributors",
  ADMIN_SECRET: "c".repeat(64),
});
before(async () => {
  await migrate(pool);
});
after(async () => {
  await pool.end();
});

test("discovery returns project configuration and persistent identity without secrets", async () => {
  const app = await createApp(pool, config);
  const response = await app.inject("/api/v1/project");
  assert.equal(response.statusCode, 200);
  const project = response.json();
  assert.match(
    project.installationId,
    /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/,
  );
  assert.deepEqual(project, {
    installationId: project.installationId,
    name: "Meadow Survey",
    apiVersion: 1,
    allowVisitorSpotCreation: false,
    map: {
      tileUrl: "https://tile.openstreetmap.org/{z}/{x}/{y}.png",
      attribution: "© OpenStreetMap contributors",
    },
    stabilisation: {
      enabled: false,
      methods: [],
      defaultMethod: "original",
      showOnlyReadyDefault: false,
    },
    uploadImage: null,
  });
  assert.ok(!response.body.includes("c".repeat(64)));
  assert.ok(!response.body.includes("not-disclosed"));
  const second = await createApp(pool, config);
  assert.equal(
    (await second.inject("/api/v1/project")).json().installationId,
    project.installationId,
  );
  assert.equal((await app.inject("/health/ready")).statusCode, 200);
  await app.close();
  await second.close();
});

test("discovery advertises bounded per-project upload JPEG policy", async () => {
  assert.equal(
    readConfig({
      DATABASE_URL: "postgres://localhost/test",
      ADMIN_SECRET: "c".repeat(64),
      UPLOAD_IMAGE_COMPRESSION: "true",
    }).uploadImageMaxBytes,
    8 * 1024 * 1024,
  );
  const enabled = readConfig({
    DATABASE_URL: "postgres://not-disclosed",
    ADMIN_SECRET: "c".repeat(64),
    UPLOAD_IMAGE_COMPRESSION: "true",
    UPLOAD_IMAGE_MAX_EDGE: "2560",
    UPLOAD_IMAGE_QUALITY: "85",
    UPLOAD_IMAGE_MAX_BYTES: "5242880",
  });
  const app = await createApp(pool, enabled);
  try {
    assert.deepEqual((await app.inject("/api/v1/project")).json().uploadImage, {
      maxEdge: 2560,
      quality: 85,
      maxBytes: 5242880,
    });
  } finally {
    await app.close();
  }
  for (const invalid of [
    { UPLOAD_IMAGE_COMPRESSION: "yes" },
    { UPLOAD_IMAGE_COMPRESSION: "true", UPLOAD_IMAGE_MAX_EDGE: "0" },
    { UPLOAD_IMAGE_COMPRESSION: "true", UPLOAD_IMAGE_QUALITY: "101" },
    { UPLOAD_IMAGE_COMPRESSION: "true", UPLOAD_IMAGE_MAX_BYTES: "0" },
  ]) {
    assert.throws(() =>
      readConfig({
        DATABASE_URL: "postgres://localhost/test",
        ADMIN_SECRET: "c".repeat(64),
        ...invalid,
      }),
    );
  }
});

test("unavailable database produces a recoverable service error", async () => {
  const unavailable = new pg.Pool({
    connectionString: "postgres://postgres:unused@127.0.0.1:1/none",
    connectionTimeoutMillis: 200,
  });
  const app = await createApp(unavailable, config);
  for (const url of ["/api/v1/project", "/health/ready"]) {
    const response = await app.inject(url);
    assert.equal(response.statusCode, 503);
    assert.deepEqual(response.json(), {
      error: "Project temporarily unavailable",
    });
  }
  await app.close();
  await unavailable.end();
});

test("configuration rejects unsafe or malformed values before startup", () => {
  assert.equal(
    readConfig({
      DATABASE_URL: "postgres://localhost/test",
      ADMIN_SECRET: "c".repeat(64),
    }).name,
    "Oxbow Project",
  );
  for (const patch of [
    { PROJECT_NAME: " " },
    { ALLOW_VISITOR_SPOT_CREATION: "yes" },
    { PORT: "3.4" },
    { PORT: "70000" },
    { MAP_TILE_URL: "http://tiles.example/{z}/{x}/{y}" },
    { MAP_TILE_URL: "https://user:pass@tiles.example/{z}/{x}/{y}" },
  ]) {
    assert.throws(() =>
      readConfig({
        DATABASE_URL: "postgres://localhost/test",
        ADMIN_SECRET: "c".repeat(64),
        ...patch,
      }),
    );
  }
  assert.throws(() => readConfig({}));
  assert.equal(
    readConfig({
      DATABASE_URL: "postgres://localhost/test",
      ADMIN_SECRET: "c".repeat(64),
      ALLOW_VISITOR_SPOT_CREATION: "true",
    }).allowVisitorSpotCreation,
    true,
  );
});

test("stabilised-only default requires an enabled aligned default method", () => {
  const base = {
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: "c".repeat(64),
    STABILISATION_ENABLED: "true",
    STABILISATION_DEFAULT: "sift_similarity",
  };
  assert.equal(readConfig(base).stabilisation.showOnlyReadyDefault, false);
  assert.equal(
    readConfig({ ...base, STABILISATION_ONLY_DEFAULT: "true" }).stabilisation
      .showOnlyReadyDefault,
    true,
  );
  for (const patch of [
    { STABILISATION_ONLY_DEFAULT: "yes" },
    { STABILISATION_DEFAULT: "original", STABILISATION_ONLY_DEFAULT: "true" },
    { STABILISATION_ENABLED: "false", STABILISATION_ONLY_DEFAULT: "true" },
  ]) {
    assert.throws(() => readConfig({ ...base, ...patch }));
  }
});

test("stabilisation defaults to disabled and rejects invalid method combinations", () => {
  const base = {
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: "c".repeat(64),
  };
  assert.deepEqual(readConfig(base).stabilisation, {
    enabled: false,
    methods: ["sift_similarity"],
    defaultMethod: "original",
    showOnlyReadyDefault: false,
  });
  assert.deepEqual(
    readConfig({
      ...base,
      STABILISATION_ENABLED: "true",
      STABILISATION_METHODS: "ecc_rigid,sift_perspective",
      STABILISATION_DEFAULT: "ecc_rigid",
    }).stabilisation,
    {
      enabled: true,
      methods: ["ecc_rigid", "sift_perspective"],
      defaultMethod: "ecc_rigid",
      showOnlyReadyDefault: false,
    },
  );
  for (const patch of [
    { STABILISATION_ENABLED: "yes" },
    { STABILISATION_ENABLED: "true", STABILISATION_METHODS: "" },
    { STABILISATION_ENABLED: "true", STABILISATION_METHODS: "unknown" },
    {
      STABILISATION_ENABLED: "true",
      STABILISATION_METHODS: "ecc_rigid,ecc_rigid",
    },
    { STABILISATION_ENABLED: "true", STABILISATION_DEFAULT: "ecc_rigid" },
  ]) {
    assert.throws(() => readConfig({ ...base, ...patch }));
  }
});

test("discovery publishes only enabled stabilisation methods", async () => {
  const enabled = readConfig({
    DATABASE_URL: "postgres://not-disclosed",
    ADMIN_SECRET: "c".repeat(64),
    STABILISATION_ENABLED: "true",
    STABILISATION_METHODS: "sift_similarity,ecc_rigid",
    STABILISATION_DEFAULT: "sift_similarity",
  });
  const app = await createApp(pool, enabled);
  const response = await app.inject("/api/v1/project");
  assert.equal(response.statusCode, 200);
  assert.deepEqual(response.json().stabilisation, {
    enabled: true,
    methods: ["sift_similarity", "ecc_rigid"],
    defaultMethod: "sift_similarity",
    showOnlyReadyDefault: false,
  });
  assert.ok(!response.body.includes("c".repeat(64)));
  await app.close();
});
