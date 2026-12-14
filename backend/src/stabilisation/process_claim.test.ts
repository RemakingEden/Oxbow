import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { writeFile } from "node:fs/promises";
import test from "node:test";
import { bytes, fixture, manifest } from "../../test/spot_fixture.js";
import { MemoryS3 } from "../../test/memory_s3.js";
import { readConfig } from "../config.js";
import { S3PhotoStorage } from "../spots/s3_photo_storage.js";
import { SpotStorage } from "../spots/spot_storage.js";
import { ClaimStore, derivedRelativePath } from "./claim_store.js";
import { processClaim } from "./process_claim.js";
import { S3DerivedStorage } from "./s3_derived_storage.js";

const png = Buffer.from(
  "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLttAAAAABJRU5ErkJggg==",
  "base64",
);

function repeatOf(base: ReturnType<typeof manifest>) {
  return {
    ...manifest(),
    name: base.name,
    position: null,
    referenceObservationId: base.observationId,
    spotPosition: {
      latitude: base.position.latitude,
      longitude: base.position.longitude,
    },
    locationStatus: "unavailable",
  };
}

test("S3 worker stores an aligned PNG before publishing the repeat", async () => {
  const installation = await fixture();
  const s3 = new MemoryS3();
  const photos = new S3PhotoStorage(s3.asClient(), "arta-test-photos");
  const derived = new S3DerivedStorage(s3.asClient(), "arta-test-photos");
  const stabilisation = readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: "a".repeat(64),
    STABILISATION_ENABLED: "true",
    STABILISATION_METHODS: "sift_similarity",
  }).stabilisation;
  try {
    const storage = new SpotStorage(installation.pool, photos, stabilisation);
    const spotId = randomUUID();
    const baseline = manifest();
    await storage.save(spotId, baseline, bytes);
    const repeat = repeatOf(baseline);
    await storage.saveRepeat(spotId, repeat.observationId, repeat, bytes);
    const claims = new ClaimStore(installation.pool, stabilisation);
    const claim = await claims.claim(new Date(Date.now() + 1000));
    assert.ok(claim);
    await processClaim(
      installation.pool,
      claims,
      photos,
      derived,
      async (_reference, _source, _method, output) => {
        await writeFile(output, png);
        return {
          status: "succeeded",
          coverage: 0.9,
          diagnostics: {
            matrix: [
              [1, 0, 0],
              [0, 1, 0],
              [0, 0, 1],
            ],
          },
        };
      },
      claim,
    );
    const path = derivedRelativePath(claim);
    assert.deepEqual(s3.objects.get(path), png);
    assert.equal((await storage.history(spotId)).observations.length, 2);
  } finally {
    await installation.close();
  }
});

test("S3 write failure leaves alignment retryable and never publishes a missing PNG", async () => {
  const installation = await fixture();
  const s3 = new MemoryS3();
  const photos = new S3PhotoStorage(s3.asClient(), "arta-test-photos");
  const derived = new S3DerivedStorage(s3.asClient(), "arta-test-photos");
  const stabilisation = readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: "a".repeat(64),
    STABILISATION_ENABLED: "true",
    STABILISATION_METHODS: "sift_similarity",
  }).stabilisation;
  try {
    const storage = new SpotStorage(installation.pool, photos, stabilisation);
    const spotId = randomUUID();
    const baseline = manifest();
    await storage.save(spotId, baseline, bytes);
    const repeat = repeatOf(baseline);
    await storage.saveRepeat(spotId, repeat.observationId, repeat, bytes);
    const claims = new ClaimStore(installation.pool, stabilisation);
    const claim = await claims.claim(new Date(Date.now() + 1000));
    assert.ok(claim);
    s3.failNextPut = true;
    await processClaim(
      installation.pool,
      claims,
      photos,
      derived,
      async (_reference, _source, _method, output) => {
        await writeFile(output, png);
        return {
          status: "succeeded",
          coverage: 0.9,
          diagnostics: {
            matrix: [
              [1, 0, 0],
              [0, 1, 0],
              [0, 0, 1],
            ],
          },
        };
      },
      claim,
    );
    assert.equal(s3.objects.has(derivedRelativePath(claim)), false);
    assert.equal((await storage.history(spotId)).observations.length, 1);
    const row = await installation.pool.query<{ status: string }>(
      "SELECT status FROM stabilisation_work WHERE work_id=$1",
      [claim.workId],
    );
    assert.equal(row.rows[0]?.status, "pending");
  } finally {
    await installation.close();
  }
});

test("late S3 worker removes its output after a newer claim takes the lease", async () => {
  const installation = await fixture();
  const s3 = new MemoryS3();
  const photos = new S3PhotoStorage(s3.asClient(), "arta-test-photos");
  const derived = new S3DerivedStorage(s3.asClient(), "arta-test-photos");
  const stabilisation = readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: "a".repeat(64),
    STABILISATION_ENABLED: "true",
    STABILISATION_METHODS: "sift_similarity",
  }).stabilisation;
  try {
    const storage = new SpotStorage(installation.pool, photos, stabilisation);
    const spotId = randomUUID();
    const baseline = manifest();
    await storage.save(spotId, baseline, bytes);
    const repeat = repeatOf(baseline);
    await storage.saveRepeat(spotId, repeat.observationId, repeat, bytes);
    const claims = new ClaimStore(installation.pool, stabilisation);
    const start = new Date(Date.now() + 1000);
    const first = await claims.claim(start);
    assert.ok(first);
    const second = await claims.claim(new Date(start.getTime() + 6 * 60_000));
    assert.ok(second);
    await processClaim(
      installation.pool,
      claims,
      photos,
      derived,
      async (_reference, _source, _method, output) => {
        await writeFile(output, png);
        return {
          status: "succeeded",
          coverage: 0.9,
          diagnostics: {
            matrix: [
              [1, 0, 0],
              [0, 1, 0],
              [0, 0, 1],
            ],
          },
        };
      },
      first,
    );
    assert.equal(s3.objects.has(derivedRelativePath(first)), false);
    assert.equal((await storage.history(spotId)).observations.length, 1);
  } finally {
    await installation.close();
  }
});
