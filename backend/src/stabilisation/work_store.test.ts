import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { test } from "node:test";
import { bytes, fixture, manifest } from "../../test/spot_fixture.js";
import { readConfig } from "../config.js";
import { PhotoFiles } from "../spots/photo_files.js";
import { SpotStorage } from "../spots/spot_storage.js";
import { WorkStore } from "./work_store.js";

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

test("migration preserves existing published observations and adds work storage", async () => {
  const installation = await fixture();
  try {
    const storage = new SpotStorage(
      installation.pool,
      new PhotoFiles(installation.root),
    );
    const baseline = manifest();
    const spotId = randomUUID();
    await storage.save(spotId, baseline, bytes);
    const rows = await installation.pool.query(
      "SELECT publication_state FROM observations WHERE observation_id = $1",
      [baseline.observationId],
    );
    assert.equal(rows.rows[0].publication_state, "visible");
    const work = await installation.pool.query(
      "SELECT count(*)::integer AS total FROM stabilisation_work",
    );
    assert.equal(work.rows[0].total, 0);
  } finally {
    await installation.close();
  }
});

test("enabled repeat saves an original but hides it until enabled methods finish", async () => {
  const installation = await fixture();
  try {
    const stabilisation = readConfig({
      DATABASE_URL: "postgres://localhost/test",
      ADMIN_SECRET: "a".repeat(64),
      STABILISATION_ENABLED: "true",
      STABILISATION_METHODS: "sift_similarity,ecc_rigid",
      STABILISATION_DEFAULT: "original",
    }).stabilisation;
    const storage = new SpotStorage(
      installation.pool,
      new PhotoFiles(installation.root),
      stabilisation,
    );
    const spotId = randomUUID();
    const baseline = manifest();
    const first = await storage.save(spotId, baseline, bytes);
    assert.equal(first.publicationState, "visible");
    const repeat = repeatOf(baseline);
    const receipt = await storage.saveRepeat(
      spotId,
      repeat.observationId,
      repeat,
      bytes,
    );
    assert.equal(receipt.state, "complete");
    assert.equal(receipt.publicationState, "processing");
    assert.equal((await storage.history(spotId)).observations.length, 1);
    await assert.rejects(storage.getImage(repeat.observationId), {
      statusCode: 404,
    });
    const work = await installation.pool.query<{ method: string }>(
      "SELECT method FROM stabilisation_work WHERE observation_id = $1 ORDER BY method",
      [repeat.observationId],
    );
    assert.deepEqual(
      work.rows.map((row) => row.method),
      ["ecc_rigid", "sift_similarity"],
    );
    const retry = await storage.saveRepeat(
      spotId,
      repeat.observationId,
      repeat,
      bytes,
    );
    assert.deepEqual(retry, receipt);
    await installation.pool.query(
      "UPDATE stabilisation_work SET status = 'failed' WHERE observation_id = $1 AND method = 'ecc_rigid'",
      [repeat.observationId],
    );
    assert.equal((await storage.history(spotId)).observations.length, 1);
    await installation.pool.query(
      "UPDATE stabilisation_work SET status = 'succeeded' WHERE observation_id = $1 AND method = 'sift_similarity'",
      [repeat.observationId],
    );
    await storage.publishIfSettled(repeat.observationId);
    assert.equal((await storage.history(spotId)).observations.length, 2);
    assert.equal(
      (await storage.getImage(repeat.observationId)).bytes.length,
      bytes.length,
    );
    assert.equal(
      (await storage.saveRepeat(spotId, repeat.observationId, repeat, bytes))
        .publicationState,
      "visible",
    );
  } finally {
    await installation.close();
  }
});

test("enabling stabilisation backfills old repeats without hiding their originals", async () => {
  const installation = await fixture();
  try {
    const storage = new SpotStorage(
      installation.pool,
      new PhotoFiles(installation.root),
    );
    const spotId = randomUUID();
    const baseline = manifest();
    await storage.save(spotId, baseline, bytes);
    const repeat = repeatOf(baseline);
    await storage.saveRepeat(spotId, repeat.observationId, repeat, bytes);
    const config = readConfig({
      DATABASE_URL: "postgres://localhost/test",
      ADMIN_SECRET: "a".repeat(64),
      STABILISATION_ENABLED: "true",
      STABILISATION_METHODS: "sift_similarity,ecc_rigid",
    });
    const workStore = new WorkStore(installation.pool, config.stabilisation);
    await workStore.reconcile(new Date());
    await workStore.reconcile(new Date());
    const work = await installation.pool.query<{
      method: string;
      required_for_publication: boolean;
    }>(
      "SELECT method, required_for_publication FROM stabilisation_work WHERE observation_id = $1 ORDER BY method",
      [repeat.observationId],
    );
    assert.deepEqual(work.rows, [
      { method: "ecc_rigid", required_for_publication: false },
      { method: "sift_similarity", required_for_publication: false },
    ]);
    assert.equal((await storage.history(spotId)).observations.length, 2);
    assert.deepEqual(
      (await storage.getImage(repeat.observationId)).bytes,
      bytes,
    );
  } finally {
    await installation.close();
  }
});

test("reconciliation releases an unpublished repeat after its deadline even if no worker claimed it", async () => {
  const installation = await fixture();
  try {
    const config = readConfig({
      DATABASE_URL: "postgres://localhost/test",
      ADMIN_SECRET: "a".repeat(64),
      STABILISATION_ENABLED: "true",
      STABILISATION_METHODS: "sift_similarity",
    });
    const storage = new SpotStorage(
      installation.pool,
      new PhotoFiles(installation.root),
      config.stabilisation,
    );
    const spotId = randomUUID();
    const baseline = manifest();
    await storage.save(spotId, baseline, bytes);
    const repeat = repeatOf(baseline);
    await storage.saveRepeat(spotId, repeat.observationId, repeat, bytes);
    await installation.pool.query(
      "UPDATE observations SET publication_deadline = $2 WHERE observation_id = $1",
      [repeat.observationId, new Date("2026-01-01T00:00:00Z")],
    );
    const workStore = new WorkStore(installation.pool, config.stabilisation);
    await workStore.reconcile(new Date("2026-01-01T00:01:00Z"));
    await workStore.reconcile(new Date("2026-01-01T00:02:00Z"));
    const work = await installation.pool.query<{
      generation: number;
      status: string;
      required_for_publication: boolean;
    }>(
      "SELECT generation, status, required_for_publication FROM stabilisation_work WHERE observation_id = $1 ORDER BY generation",
      [repeat.observationId],
    );
    assert.deepEqual(work.rows, [
      { generation: 1, status: "failed", required_for_publication: true },
      { generation: 2, status: "pending", required_for_publication: false },
    ]);
    assert.equal((await storage.history(spotId)).observations.length, 2);
  } finally {
    await installation.close();
  }
});

test("disabling stabilisation cancels pending requirements and releases the original", async () => {
  const installation = await fixture();
  try {
    const enabled = readConfig({
      DATABASE_URL: "postgres://localhost/test",
      ADMIN_SECRET: "a".repeat(64),
      STABILISATION_ENABLED: "true",
      STABILISATION_METHODS: "sift_similarity,ecc_rigid",
    });
    const storage = new SpotStorage(
      installation.pool,
      new PhotoFiles(installation.root),
      enabled.stabilisation,
    );
    const spotId = randomUUID();
    const baseline = manifest();
    await storage.save(spotId, baseline, bytes);
    const repeat = repeatOf(baseline);
    await storage.saveRepeat(spotId, repeat.observationId, repeat, bytes);
    const disabled = readConfig({
      DATABASE_URL: "postgres://localhost/test",
      ADMIN_SECRET: "a".repeat(64),
    });
    await new WorkStore(installation.pool, disabled.stabilisation).reconcile(
      new Date(),
    );
    const work = await installation.pool.query<{ status: string }>(
      "SELECT status FROM stabilisation_work WHERE observation_id = $1",
      [repeat.observationId],
    );
    assert.deepEqual(
      work.rows.map((row) => row.status),
      ["cancelled", "cancelled"],
    );
    assert.equal((await storage.history(spotId)).observations.length, 2);
    await new WorkStore(installation.pool, enabled.stabilisation).reconcile(
      new Date(),
    );
    const restarted = await installation.pool.query<{
      method: string;
      generation: number;
      status: string;
      required_for_publication: boolean;
    }>(
      "SELECT method, generation, status, required_for_publication FROM stabilisation_work WHERE observation_id = $1 AND status = 'pending' ORDER BY method",
      [repeat.observationId],
    );
    assert.deepEqual(restarted.rows, [
      {
        method: "ecc_rigid",
        generation: 2,
        status: "pending",
        required_for_publication: false,
      },
      {
        method: "sift_similarity",
        generation: 2,
        status: "pending",
        required_for_publication: false,
      },
    ]);
  } finally {
    await installation.close();
  }
});

test("removing one method keeps publication gated by the remaining method", async () => {
  const installation = await fixture();
  try {
    const configuration = readConfig({
      DATABASE_URL: "postgres://localhost/test",
      ADMIN_SECRET: "a".repeat(64),
      STABILISATION_ENABLED: "true",
      STABILISATION_METHODS: "sift_similarity,ecc_rigid",
    }).stabilisation;
    const storage = new SpotStorage(
      installation.pool,
      new PhotoFiles(installation.root),
      configuration,
    );
    const spotId = randomUUID();
    const baseline = manifest();
    await storage.save(spotId, baseline, bytes);
    const repeat = repeatOf(baseline);
    await storage.saveRepeat(spotId, repeat.observationId, repeat, bytes);
    const reduced = readConfig({
      DATABASE_URL: "postgres://localhost/test",
      ADMIN_SECRET: "a".repeat(64),
      STABILISATION_ENABLED: "true",
      STABILISATION_METHODS: "sift_similarity",
    }).stabilisation;
    const workStore = new WorkStore(installation.pool, reduced);
    await workStore.reconcile(new Date());
    const work = await installation.pool.query<{
      method: string;
      status: string;
    }>(
      "SELECT method, status FROM stabilisation_work WHERE observation_id = $1 ORDER BY method",
      [repeat.observationId],
    );
    assert.deepEqual(work.rows, [
      { method: "ecc_rigid", status: "cancelled" },
      { method: "sift_similarity", status: "pending" },
    ]);
    assert.equal((await storage.history(spotId)).observations.length, 1);
    await installation.pool.query(
      "UPDATE stabilisation_work SET status = 'failed' WHERE observation_id = $1 AND method = 'sift_similarity'",
      [repeat.observationId],
    );
    await workStore.reconcile(new Date());
    assert.equal((await storage.history(spotId)).observations.length, 2);
  } finally {
    await installation.close();
  }
});

test("an unsupported algorithm version releases publication and queues the active version", async () => {
  const installation = await fixture();
  try {
    const configuration = readConfig({
      DATABASE_URL: "postgres://localhost/test",
      ADMIN_SECRET: "a".repeat(64),
      STABILISATION_ENABLED: "true",
      STABILISATION_METHODS: "sift_similarity",
    }).stabilisation;
    const storage = new SpotStorage(
      installation.pool,
      new PhotoFiles(installation.root),
      configuration,
    );
    const spotId = randomUUID();
    const baseline = manifest();
    await storage.save(spotId, baseline, bytes);
    const repeat = repeatOf(baseline);
    await storage.saveRepeat(spotId, repeat.observationId, repeat, bytes);
    await installation.pool.query(
      "UPDATE stabilisation_work SET algorithm_version = 99 WHERE observation_id = $1",
      [repeat.observationId],
    );
    await new WorkStore(installation.pool, configuration).reconcile(new Date());
    const work = await installation.pool.query<{
      algorithm_version: number;
      status: string;
      required_for_publication: boolean;
    }>(
      "SELECT algorithm_version, status, required_for_publication FROM stabilisation_work WHERE observation_id = $1 ORDER BY algorithm_version",
      [repeat.observationId],
    );
    assert.deepEqual(work.rows, [
      {
        algorithm_version: 2,
        status: "pending",
        required_for_publication: false,
      },
      {
        algorithm_version: 99,
        status: "failed",
        required_for_publication: true,
      },
    ]);
    assert.equal((await storage.history(spotId)).observations.length, 2);
  } finally {
    await installation.close();
  }
});

test("reconciliation regenerates existing stabilised images from saved originals", async () => {
  const installation = await fixture();
  try {
    const configuration = readConfig({
      DATABASE_URL: "postgres://localhost/test",
      ADMIN_SECRET: "a".repeat(64),
      STABILISATION_ENABLED: "true",
      STABILISATION_METHODS: "sift_similarity",
    }).stabilisation;
    const storage = new SpotStorage(
      installation.pool,
      new PhotoFiles(installation.root),
      configuration,
    );
    const spotId = randomUUID();
    const baseline = manifest();
    await storage.save(spotId, baseline, bytes);
    const repeat = repeatOf(baseline);
    await storage.saveRepeat(spotId, repeat.observationId, repeat, bytes);
    await installation.pool.query(
      "UPDATE stabilisation_work SET status = 'succeeded', algorithm_version = 1 WHERE observation_id = $1",
      [repeat.observationId],
    );
    await storage.publishIfSettled(repeat.observationId);

    await new WorkStore(installation.pool, configuration).reconcile(new Date());

    const work = await installation.pool.query<{
      algorithm_version: number;
      status: string;
    }>(
      "SELECT algorithm_version, status FROM stabilisation_work WHERE observation_id = $1 ORDER BY algorithm_version",
      [repeat.observationId],
    );
    assert.deepEqual(work.rows, [
      { algorithm_version: 1, status: "succeeded" },
      { algorithm_version: 2, status: "pending" },
    ]);
    assert.equal((await storage.history(spotId)).observations.length, 2);
  } finally {
    await installation.close();
  }
});

test("backfill schedules bounded pages and eventually reaches every existing repeat", async () => {
  const installation = await fixture();
  try {
    const storage = new SpotStorage(
      installation.pool,
      new PhotoFiles(installation.root),
    );
    const spotId = randomUUID();
    const baseline = manifest();
    await storage.save(spotId, baseline, bytes);
    for (
      let observationNumber = 0;
      observationNumber < 51;
      observationNumber++
    ) {
      const repeat = repeatOf(baseline);
      await storage.saveRepeat(spotId, repeat.observationId, repeat, bytes);
    }
    const configuration = readConfig({
      DATABASE_URL: "postgres://localhost/test",
      ADMIN_SECRET: "a".repeat(64),
      STABILISATION_ENABLED: "true",
      STABILISATION_METHODS: "sift_similarity",
    }).stabilisation;
    const workStore = new WorkStore(installation.pool, configuration);
    await workStore.reconcile(new Date());
    const firstPage = await installation.pool.query<{ total: number }>(
      "SELECT count(*)::integer AS total FROM stabilisation_work",
    );
    assert.equal(firstPage.rows[0].total, 50);
    await workStore.reconcile(new Date());
    const secondPage = await installation.pool.query<{ total: number }>(
      "SELECT count(*)::integer AS total FROM stabilisation_work",
    );
    assert.equal(secondPage.rows[0].total, 51);
    assert.equal(
      (await storage.history(spotId, undefined, 100)).observations.length,
      52,
    );
  } finally {
    await installation.close();
  }
});
