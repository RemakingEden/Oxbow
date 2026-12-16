import assert from "node:assert/strict";
import test from "node:test";
import { readConfig, readDatabaseUrl } from "../config.js";

test("cloud database credentials build a private TLS PostgreSQL URL without logging secrets", () => {
  const url = readDatabaseUrl({
    DATABASE_CREDENTIALS: JSON.stringify({
      username: "arta",
      password: "p@ss/word",
    }),
    DB_HOST: "db.internal.example",
    DB_NAME: "arta",
  });
  assert.equal(new URL(url).username, "arta");
  assert.equal(new URL(url).password, "p%40ss%2Fword");
  assert.equal(new URL(url).searchParams.get("sslmode"), "verify-full");
  assert.throws(
    () =>
      readDatabaseUrl({
        DATABASE_CREDENTIALS: "not-json",
        DB_HOST: "db.internal.example",
        DB_NAME: "arta",
      }),
    /JSON object/,
  );
});

const required = {
  DATABASE_URL: "postgres://localhost/arta",
  ADMIN_SECRET: "a".repeat(64),
};

test("Render-generated 256-bit administrator secrets are accepted", () => {
  const secret = Buffer.alloc(32, 7).toString("base64");
  assert.equal(
    readConfig({ ...required, ADMIN_SECRET: secret }).adminSecret,
    secret,
  );
  assert.equal(
    readConfig({ ...required, ADMIN_SECRET: secret.slice(0, -1) }).adminSecret,
    secret.slice(0, -1),
  );
});

test("administrator password accepts eight or more user-chosen characters", () => {
  for (const value of ["12345678", "Words with SPACES!", "café 🔑🚪🌳"]) {
    assert.equal(
      readConfig({ ...required, ADMIN_SECRET: value }).adminSecret,
      value,
    );
  }
  assert.throws(() => readConfig({ ...required, ADMIN_SECRET: "1234567" }));
});

test("Render's password prompt configures administrator access", () => {
  const password = "Words with SPACES!";
  const render = {
    DATABASE_URL: required.DATABASE_URL,
    ADMIN_PASSWORD_MIN_8_CHARACTERS_CHOOSE_STRONG_PASSWORD: password,
  };
  assert.equal(readConfig(render).adminSecret, password);
  assert.equal(readConfig({ ...required, ...render }).adminSecret, password);
  assert.throws(() =>
    readConfig({
      ...render,
      ADMIN_PASSWORD_MIN_8_CHARACTERS_CHOOSE_STRONG_PASSWORD: "short",
    }),
  );
});

test("local projects keep filesystem photos by default", () => {
  const config = readConfig({
    ...required,
    PHOTO_DIRECTORY: "/tmp/arta-photos",
  });
  assert.deepEqual(config.photoStorage, {
    kind: "filesystem",
    directory: "/tmp/arta-photos",
  });
});

test("database timeout accepts a longer cloud startup deadline", () => {
  const config = readConfig({ ...required, DATABASE_TIMEOUT_MS: "45000" });
  assert.equal(config.databaseTimeoutMilliseconds, 45000);
});

test("database timeout rejects invalid values", () => {
  for (const value of ["0", "-1", "abc", "60001", "1.5"]) {
    assert.throws(() =>
      readConfig({ ...required, DATABASE_TIMEOUT_MS: value }),
    );
  }
});

test("spot publication interval defaults to one hour and can be disabled", () => {
  assert.equal(readConfig(required).spotMinPublicationIntervalSeconds, 3600);
  assert.equal(
    readConfig({ ...required, SPOT_MIN_PUBLICATION_INTERVAL_SECONDS: "0" })
      .spotMinPublicationIntervalSeconds,
    0,
  );
  for (const value of ["-1", "1.5", "abc", "604801"]) {
    assert.throws(() =>
      readConfig({ ...required, SPOT_MIN_PUBLICATION_INTERVAL_SECONDS: value }),
    );
  }
});

test("spot removal window defaults to 30 days and rejects unsafe values", () => {
  assert.equal(readConfig(required).spotRemovalDays, 30);
  assert.equal(
    readConfig({ ...required, SPOT_REMOVAL_DAYS: "90" }).spotRemovalDays,
    90,
  );
  for (const value of ["0", "-1", "3651", "1.5", "oops"]) {
    assert.throws(() => readConfig({ ...required, SPOT_REMOVAL_DAYS: value }));
  }
});

test("an S3 project requires a private bucket and region", () => {
  const config = readConfig({
    ...required,
    PHOTO_STORAGE: "s3",
    S3_BUCKET: "arta-project-photos",
    AWS_REGION: "eu-west-2",
  });
  assert.deepEqual(config.photoStorage, {
    kind: "s3",
    bucket: "arta-project-photos",
    region: "eu-west-2",
  });
});

test("S3 configuration rejects missing bucket and region", () => {
  assert.throws(() => readConfig({ ...required, PHOTO_STORAGE: "s3" }));
  assert.throws(() =>
    readConfig({ ...required, PHOTO_STORAGE: "s3", S3_BUCKET: "arta" }),
  );
});

test("S3 accepts enabled stabilisation", () => {
  const config = readConfig({
    ...required,
    PHOTO_STORAGE: "s3",
    S3_BUCKET: "arta-project-photos",
    AWS_REGION: "eu-west-2",
    STABILISATION_ENABLED: "true",
  });
  assert.equal(config.stabilisation.enabled, true);
});

test("nudity check requires an AWS region when enabled", () => {
  assert.equal(readConfig(required).nudityCheck?.enabled, false);
  assert.throws(
    () => readConfig({ ...required, NUDITY_CHECK_ENABLED: "true" }),
    /AWS_REGION/,
  );
  assert.deepEqual(
    readConfig({
      ...required,
      NUDITY_CHECK_ENABLED: "true",
      AWS_REGION: "eu-west-2",
    }).nudityCheck,
    { enabled: true, region: "eu-west-2" },
  );
  assert.throws(
    () => readConfig({ ...required, NUDITY_CHECK_ENABLED: "yes" }),
    /NUDITY_CHECK_ENABLED/,
  );
});
