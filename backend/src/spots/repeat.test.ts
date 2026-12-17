import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { test } from "node:test";
import { fixture, manifest, bytes } from "../../test/spot_fixture.js";
import { createApp } from "../app.js";
import { readConfig } from "../config.js";
import { migrate } from "../database.js";
import { PhotoFiles } from "./photo_files.js";
import { SpotStorage } from "./spot_storage.js";

function repeat(
  base: ReturnType<typeof manifest>,
  observationId = randomUUID(),
) {
  return {
    ...manifest(),
    observationId,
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
function multipart(metadata: unknown) {
  const testContributor = randomUUID();
  const boundary = "repeat-test";
  return {
    headers: {
      "x-oxbow-contributor": testContributor,
      "content-type": "multipart/form-data; boundary=" + boundary,
    },
    payload: Buffer.concat([
      Buffer.from(
        `--${boundary}\r\nContent-Disposition: form-data; name="metadata"\r\n\r\n${JSON.stringify(metadata)}\r\n--${boundary}\r\nContent-Disposition: form-data; name="image"; filename="repeat.jpg"\r\nContent-Type: image/jpeg\r\n\r\n`,
      ),
      bytes,
      Buffer.from(`\r\n--${boundary}--\r\n`),
    ]),
  };
}

test("visitor repeat waits one hour while administrator may publish now", async () => {
  const f = await fixture();
  const spotId = randomUUID();
  const baseline = manifest();
  await new SpotStorage(f.pool, new PhotoFiles(f.root)).save(
    spotId,
    baseline,
    bytes,
  );
  const app = await createApp(
    f.pool,
    readConfig({
      DATABASE_URL: "postgres://localhost/test",
      ADMIN_SECRET: "a".repeat(64),
      PHOTO_DIRECTORY: f.root,
    }),
  );
  const next = repeat(baseline);
  const body = multipart(next);
  const url = `/api/v1/spots/${spotId}/observations/${next.observationId}`;
  try {
    const availabilityUrl = `/api/v1/spots/${spotId}/capture-availability`;
    const availability = await app.inject({
      url: availabilityUrl,
      headers: { "x-rewilding-installation": f.id },
    });
    assert.equal(availability.statusCode, 200, availability.body);
    assert.ok(availability.json().retryAfterSeconds > 0);
    assert.equal(availability.headers["cache-control"], "no-store");
    const adminAvailability = await app.inject({
      url: availabilityUrl,
      headers: {
        "x-rewilding-installation": f.id,
        authorization: `Bearer ${"a".repeat(64)}`,
      },
    });
    assert.deepEqual(adminAvailability.json(), { retryAfterSeconds: 0 });
    const visitor = await app.inject({
      method: "PUT",
      url,
      ...body,
      headers: { ...body.headers, "x-rewilding-installation": f.id },
    });
    assert.equal(visitor.statusCode, 429, visitor.body);
    assert.equal(visitor.json().code, "spot_cooldown");
    assert.ok(Number(visitor.headers["retry-after"]) > 0);
    const admin = await app.inject({
      method: "PUT",
      url,
      ...body,
      headers: {
        ...body.headers,
        "x-rewilding-installation": f.id,
        authorization: `Bearer ${"a".repeat(64)}`,
      },
    });
    assert.equal(admin.statusCode, 200, admin.body);
  } finally {
    await app.close();
    await f.close();
  }
});

test("cooldown rejection does not consume a daily upload slot", async () => {
  const f = await fixture();
  const spotId = randomUUID();
  const baseline = manifest();
  await new SpotStorage(f.pool, new PhotoFiles(f.root)).save(
    spotId,
    baseline,
    bytes,
  );
  const app = await createApp(
    f.pool,
    readConfig({
      DATABASE_URL: "postgres://localhost/test",
      ADMIN_SECRET: "a".repeat(64),
      PHOTO_DIRECTORY: f.root,
      ALLOW_VISITOR_SPOT_CREATION: "true",
      PROJECT_DAILY_UPLOAD_COUNT: "1",
    }),
  );
  try {
    const tooSoon = repeat(baseline);
    const repeatBody = multipart(tooSoon);
    assert.equal(
      (
        await app.inject({
          method: "PUT",
          url: `/api/v1/spots/${spotId}/observations/${tooSoon.observationId}`,
          ...repeatBody,
          headers: {
            ...repeatBody.headers,
            "x-rewilding-installation": f.id,
          },
        })
      ).statusCode,
      429,
    );
    const fresh = manifest();
    const freshBody = multipart(fresh);
    const accepted = await app.inject({
      method: "PUT",
      url: `/api/v1/spots/${randomUUID()}`,
      ...freshBody,
      headers: { ...freshBody.headers, "x-rewilding-installation": f.id },
    });
    assert.equal(accepted.statusCode, 200, accepted.body);
  } finally {
    await app.close();
    await f.close();
  }
});

test("a visitor may publish after the interval and retry the same receipt", async () => {
  const f = await fixture();
  const spotId = randomUUID();
  const baseline = manifest();
  await new SpotStorage(f.pool, new PhotoFiles(f.root)).save(
    spotId,
    baseline,
    bytes,
  );
  await f.pool.query(
    "UPDATE observations SET received_at=clock_timestamp()-interval '3601 seconds' WHERE observation_id=$1",
    [baseline.observationId],
  );
  const app = await createApp(
    f.pool,
    readConfig({
      DATABASE_URL: "postgres://localhost/test",
      ADMIN_SECRET: "a".repeat(64),
      PHOTO_DIRECTORY: f.root,
    }),
  );
  const next = repeat(baseline);
  const body = multipart(next);
  const request = {
    method: "PUT" as const,
    url: `/api/v1/spots/${spotId}/observations/${next.observationId}`,
    ...body,
    headers: { ...body.headers, "x-rewilding-installation": f.id },
  };
  try {
    const available = await app.inject({
      url: `/api/v1/spots/${spotId}/capture-availability`,
      headers: { "x-rewilding-installation": f.id },
    });
    assert.deepEqual(available.json(), { retryAfterSeconds: 0 });
    const first = await app.inject(request);
    assert.equal(first.statusCode, 200, first.body);
    const retry = await app.inject(request);
    assert.equal(retry.statusCode, 200, retry.body);
    assert.deepEqual(retry.json(), first.json());
  } finally {
    await app.close();
    await f.close();
  }
});
test("visitor repeat on an admin-only project appends without replacing baseline or adding map spots", async () => {
  const f = await fixture();
  try {
    const storage = new SpotStorage(f.pool, new PhotoFiles(f.root)),
      spot = randomUUID(),
      base = manifest();
    const first = await storage.save(spot, base, bytes),
      next = repeat(base);
    const app = await createApp(
      f.pool,
      readConfig({
        DATABASE_URL: "postgres://localhost/test",
        ADMIN_SECRET: "a".repeat(64),
        PHOTO_DIRECTORY: f.root,
        SPOT_MIN_PUBLICATION_INTERVAL_SECONDS: "0",
      }),
    );
    const body = multipart(next);
    const response = await app.inject({
      method: "PUT",
      url: `/api/v1/spots/${spot}/observations/${next.observationId}`,
      ...body,
      headers: { ...body.headers, "x-rewilding-installation": f.id },
    });
    assert.equal(response.statusCode, 200, response.body);
    const receipt = response.json();
    assert.equal(receipt.observationId, next.observationId);
    assert.deepEqual(
      await storage.saveRepeat(spot, next.observationId, next, bytes),
      receipt,
    );
    assert.deepEqual(await storage.getSpot(spot), {
      metadata: base,
      receipt: first,
    });
    assert.equal((await storage.list()).spots.length, 1);
    const image = await app.inject({
      url: `/api/v1/observations/${next.observationId}/image`,
      headers: { "x-rewilding-installation": f.id },
    });
    assert.equal(image.statusCode, 200);
    assert.deepEqual(image.rawPayload, bytes);
    await app.close();
  } finally {
    await f.close();
  }
});
test("repeat binds to a manually chosen baseline pin", async () => {
  const f = await fixture();
  try {
    const storage = new SpotStorage(f.pool, new PhotoFiles(f.root));
    const spot = randomUUID();
    const legacy = manifest();
    const base = {
      ...legacy,
      position: null,
      spotPosition: { latitude: 52.5, longitude: -1.25 },
      spotPositionSelection: "userConfirmed" as const,
    };
    await storage.save(spot, base, bytes);
    const observation = {
      ...manifest(),
      name: base.name,
      position: null,
      observationId: randomUUID(),
      referenceObservationId: base.observationId,
      spotPosition: base.spotPosition,
      locationStatus: "unavailable" as const,
    };
    await storage.saveRepeat(
      spot,
      observation.observationId,
      observation,
      bytes,
    );
    const mismatchedObservationId = randomUUID();
    await assert.rejects(
      storage.saveRepeat(
        spot,
        mismatchedObservationId,
        {
          ...observation,
          observationId: mismatchedObservationId,
          spotPosition: {
            latitude: legacy.position.latitude,
            longitude: legacy.position.longitude,
          },
        },
        bytes,
      ),
      { statusCode: 409 },
    );
  } finally {
    await f.close();
  }
});
test("repeat rejects missing/pending parent and mismatched reference/location/name", async () => {
  const f = await fixture();
  class Interrupted extends PhotoFiles {
    override async publish() {
      throw new Error("interrupted");
    }
  }
  try {
    const storage = new SpotStorage(f.pool, new PhotoFiles(f.root)),
      spot = randomUUID(),
      base = manifest();
    await assert.rejects(
      storage.saveRepeat(spot, randomUUID(), repeat(base), bytes),
      { statusCode: 400 },
    );
    const next = repeat(base);
    await assert.rejects(
      storage.saveRepeat(spot, next.observationId, next, bytes),
      { statusCode: 404 },
    );
    await assert.rejects(
      new SpotStorage(f.pool, new Interrupted(f.root)).save(spot, base, bytes),
    );
    await assert.rejects(
      storage.saveRepeat(spot, next.observationId, next, bytes),
      { statusCode: 404 },
    );
    await storage.reconcile();
    for (const patch of [
      { referenceObservationId: randomUUID() },
      { name: "changed" },
      { spotPosition: { latitude: 0, longitude: 0 } },
    ]) {
      await assert.rejects(
        storage.saveRepeat(
          spot,
          next.observationId,
          { ...next, ...patch },
          bytes,
        ),
        { statusCode: 409 },
      );
    }
    await assert.rejects(
      storage.saveRepeat(
        spot,
        next.observationId,
        { ...next, locationStatus: "available" },
        bytes,
      ),
      { statusCode: 400 },
    );
  } finally {
    await f.close();
  }
});
test("observation identifiers are unique across first and repeat photos", async () => {
  const f = await fixture();
  try {
    const storage = new SpotStorage(f.pool, new PhotoFiles(f.root)),
      spot = randomUUID(),
      base = manifest();
    await storage.save(spot, base, bytes);
    const collision = repeat(base, base.observationId);
    await assert.rejects(
      storage.saveRepeat(spot, collision.observationId, collision, bytes),
      { statusCode: 409 },
    );
    const next = repeat(base);
    await storage.saveRepeat(spot, next.observationId, next, bytes);
    await assert.rejects(
      storage.save(
        randomUUID(),
        { ...manifest(), observationId: next.observationId },
        bytes,
      ),
      { statusCode: 409 },
    );
    await assert.rejects(
      storage.saveRepeat(
        spot,
        next.observationId,
        { ...next, capturedAt: "2026-10-02T12:00:00.000Z" },
        bytes,
      ),
      { statusCode: 409 },
    );
  } finally {
    await f.close();
  }
});
for (const after of [false, true])
  test(`repeat publication interruption ${after ? "after" : "before"} file promotion recovers once`, async () => {
    const f = await fixture();
    class Interrupted extends PhotoFiles {
      override async publish(
        staged: string,
        id: string,
        image: { checksum: string; length: number; mediaType: string },
      ) {
        if (after) await super.publish(staged, id, image);
        throw new Error("interrupted");
      }
    }
    try {
      const storage = new SpotStorage(f.pool, new PhotoFiles(f.root)),
        spot = randomUUID(),
        base = manifest();
      const first = await storage.save(spot, base, bytes);
      const next = repeat(base);
      await assert.rejects(
        new SpotStorage(f.pool, new Interrupted(f.root)).saveRepeat(
          spot,
          next.observationId,
          next,
          bytes,
        ),
      );
      await assert.rejects(storage.getImage(next.observationId), {
        statusCode: 404,
      });
      await storage.reconcile();
      assert.deepEqual(
        (await storage.getImage(next.observationId)).bytes,
        bytes,
      );
      const receipt = await storage.saveRepeat(
        spot,
        next.observationId,
        next,
        bytes,
      );
      assert.equal(receipt.state, "complete");
      assert.deepEqual((await storage.getSpot(spot)).receipt, first);
      assert.equal(
        (await f.pool.query("SELECT count(*) FROM observations")).rows[0].count,
        "2",
      );
    } finally {
      await f.close();
    }
  });
test("migration copies existing baseline metadata/receipt without touching originals", async () => {
  const f = await fixture();
  try {
    const storage = new SpotStorage(f.pool, new PhotoFiles(f.root)),
      spot = randomUUID(),
      base = manifest();
    const first = await storage.save(spot, base, bytes);
    await f.pool.query(
      "DROP TABLE photo_reports; DROP TABLE blocked_contributors; DROP TABLE purged_observations; DROP TABLE purged_spots; DROP TABLE upload_reservations; DROP TABLE review_methods; DROP TABLE review_stages; DROP TABLE stabilisation_work; DROP TABLE observations; ALTER TABLE spot_baselines DROP COLUMN removal_state, DROP COLUMN recycled_at, DROP COLUMN purge_after, DROP COLUMN description_markdown, DROP COLUMN description_revision; DELETE FROM schema_migrations WHERE version >= 3",
    );
    await migrate(f.pool);
    assert.deepEqual(await storage.getSpot(spot), {
      metadata: base,
      receipt: first,
    });
    const row = (
      await f.pool.query("SELECT * FROM observations WHERE observation_id=$1", [
        base.observationId,
      ])
    ).rows[0];
    assert.deepEqual(row.metadata, base);
    assert.equal(row.received_at.toISOString(), first.receivedAt);
    assert.equal(row.kind, "baseline");
    assert.deepEqual((await storage.getImage(base.observationId)).bytes, bytes);
  } finally {
    await f.close();
  }
});

test("new baseline mirrors preserve full database timestamp precision", async () => {
  const f = await fixture();
  try {
    await f.pool.query(
      "ALTER TABLE spot_baselines ALTER COLUMN received_at SET DEFAULT '2026-11-02T12:00:00.123456Z'::timestamptz",
    );
    const storage = new SpotStorage(f.pool, new PhotoFiles(f.root));
    await storage.save(randomUUID(), manifest(), bytes);
    const row = (
      await f.pool.query(
        "SELECT observations.received_at = spot_baselines.received_at AS same FROM observations JOIN spot_baselines USING (spot_id)",
      )
    ).rows[0];
    assert.equal(row.same, true);
  } finally {
    await f.close();
  }
});
test("failed repeat completion retains pending ledger and recovers without altering baseline", async () => {
  const f = await fixture();
  try {
    const storage = new SpotStorage(f.pool, new PhotoFiles(f.root)),
      spot = randomUUID(),
      base = manifest();
    const first = await storage.save(spot, base, bytes),
      next = repeat(base);
    await f.pool.query(
      "CREATE FUNCTION fail_repeat() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN IF NEW.kind='repeat' AND NEW.state='complete' THEN RAISE EXCEPTION 'full'; END IF; RETURN NEW; END $$; CREATE TRIGGER fail_repeat BEFORE UPDATE ON observations FOR EACH ROW EXECUTE FUNCTION fail_repeat()",
    );
    await assert.rejects(
      storage.saveRepeat(spot, next.observationId, next, bytes),
    );
    assert.equal(
      (
        await f.pool.query(
          "SELECT state FROM observations WHERE observation_id=$1",
          [next.observationId],
        )
      ).rows[0].state,
      "pending",
    );
    assert.deepEqual((await storage.getSpot(spot)).receipt, first);
    await f.pool.query("DROP TRIGGER fail_repeat ON observations");
    await storage.reconcile();
    assert.equal(
      (await storage.saveRepeat(spot, next.observationId, next, bytes)).state,
      "complete",
    );
  } finally {
    await f.close();
  }
});
