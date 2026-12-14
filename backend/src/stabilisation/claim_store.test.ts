import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { test } from "node:test";
import { bytes, fixture, manifest } from "../../test/spot_fixture.js";
import { readConfig } from "../config.js";
import { PhotoFiles } from "../spots/photo_files.js";
import { SpotStorage } from "../spots/spot_storage.js";
import { ClaimStore } from "./claim_store.js";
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

test("an expired claim can be reclaimed and a late worker cannot publish", async () => {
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
    const claims = new ClaimStore(installation.pool, configuration);
    const firstTime = (
      await installation.pool.query<{ now: Date }>(
        "SELECT clock_timestamp() AS now",
      )
    ).rows[0]!.now;
    const metrics = await claims.metrics(firstTime);
    assert.equal(metrics.pending, 1);
    assert.equal(metrics.running, 0);
    assert.equal(metrics.backfillPending, 0);
    assert.equal(metrics.oldestBackfillPendingSeconds, null);
    const first = await claims.claim(firstTime);
    assert.ok(first);
    assert.equal(first.observationId, repeat.observationId);
    assert.equal(first.method, "sift_similarity");
    assert.equal(first.attemptCount, 1);
    assert.equal(await claims.claim(firstTime), null);
    const afterLease = new Date(firstTime.getTime() + 6 * 60_000);
    const second = await claims.claim(afterLease);
    assert.ok(second);
    assert.equal(second.attemptCount, 2);
    assert.notEqual(second.claimToken, first.claimToken);
    assert.equal(
      await claims.finish(
        first,
        { kind: "rejected", code: "insufficient_matches" },
        afterLease,
      ),
      false,
    );
    assert.equal((await storage.history(spotId)).observations.length, 1);
    assert.equal(
      await claims.finish(
        second,
        { kind: "rejected", code: "insufficient_matches" },
        afterLease,
      ),
      true,
    );
    assert.equal((await storage.history(spotId)).observations.length, 2);
  } finally {
    await installation.close();
  }
});

test("worker metrics report the oldest pending backfill", async () => {
  const installation = await fixture();
  try {
    const configuration = readConfig({
      DATABASE_URL: "postgres://localhost/test",
      ADMIN_SECRET: "a".repeat(64),
      STABILISATION_ENABLED: "true",
      STABILISATION_METHODS: "sift_similarity",
    }).stabilisation;
    const spotId = randomUUID();
    const baseline = manifest();
    const storage = new SpotStorage(
      installation.pool,
      new PhotoFiles(installation.root),
    );
    await storage.save(spotId, baseline, bytes);
    const repeat = repeatOf(baseline);
    await storage.saveRepeat(spotId, repeat.observationId, repeat, bytes);
    await new WorkStore(installation.pool, configuration).reconcile(new Date());

    const metrics = await new ClaimStore(
      installation.pool,
      configuration,
    ).metrics(new Date(Date.now() + 1000));
    assert.equal(metrics.backfillPending, 1);
    assert.ok(metrics.oldestBackfillPendingSeconds !== null);
    assert.ok(metrics.oldestBackfillPendingSeconds >= 0);
  } finally {
    await installation.close();
  }
});

test("three transient failures end the publication wait", async () => {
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
    const claims = new ClaimStore(installation.pool, configuration);
    const firstTime = new Date();
    for (let attemptNumber = 1; attemptNumber <= 3; attemptNumber++) {
      const time = new Date(firstTime.getTime() + attemptNumber * 60_000);
      const claim = await claims.claim(time);
      assert.ok(claim);
      assert.equal(claim.attemptCount, attemptNumber);
      assert.equal(
        await claims.finish(
          claim,
          { kind: "transient", code: "processor_error" },
          time,
        ),
        true,
      );
    }
    assert.equal((await storage.history(spotId)).observations.length, 2);
    assert.equal(
      await claims.claim(new Date(firstTime.getTime() + 10 * 60_000)),
      null,
    );
  } finally {
    await installation.close();
  }
});

test("a worker cannot record a path outside the derived image tree", async () => {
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
    const claims = new ClaimStore(installation.pool, configuration);
    const claimTime = (
      await installation.pool.query<{ now: Date }>(
        "SELECT clock_timestamp() AS now",
      )
    ).rows[0]!.now;
    const claim = await claims.claim(claimTime);
    assert.ok(claim);
    await assert.rejects(
      claims.finish(claim, {
        kind: "succeeded",
        path: "../outside.png",
        checksum: "f".repeat(64),
        length: 100,
        coverage: 0.8,
        diagnostics: {},
      }),
    );
    assert.equal((await storage.history(spotId)).observations.length, 1);
  } finally {
    await installation.close();
  }
});
