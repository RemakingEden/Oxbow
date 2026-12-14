import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { test } from "node:test";
import { fixture, manifest, bytes } from "../../test/spot_fixture.js";
import { createApp } from "../app.js";
import { readConfig } from "../config.js";
import { PhotoFiles } from "./photo_files.js";
import { SpotStorage } from "./spot_storage.js";

async function setup() {
  const f = await fixture();
  const storage = new SpotStorage(f.pool, new PhotoFiles(f.root));
  const spot = randomUUID(),
    base = manifest();
  await storage.save(spot, base, bytes);
  const app = await createApp(
    f.pool,
    readConfig({
      DATABASE_URL: "postgres://localhost/test",
      ADMIN_SECRET: "a".repeat(64),
      PHOTO_DIRECTORY: f.root,
    }),
  );
  const get = (suffix = "", parent = spot) =>
    app.inject({
      url: `/api/v1/spots/${parent}/observations${suffix}`,
      headers: { "x-rewilding-installation": f.id },
    });
  const add = async (capturedAt: string, observationId = randomUUID()) => {
    await storage.saveRepeat(
      spot,
      observationId,
      {
        ...manifest(),
        observationId,
        name: base.name,
        capturedAt,
        position: null,
        referenceObservationId: base.observationId,
        spotPosition: { latitude: 54, longitude: -2 },
        locationStatus: "unavailable",
      },
      bytes,
    );
    return observationId;
  };
  return {
    ...f,
    storage,
    spot,
    base,
    app,
    get,
    add,
    close: async () => {
      await app.close();
      await f.close();
    },
  };
}
test("visitor history is ordered by actual timestamp and UUID, including the reference and receipt precision", async () => {
  const f = await setup();
  try {
    const second = await f.add(
      "2026-10-01T12:00:00.000001Z",
      "22222222-2222-4222-8222-222222222222",
    );
    const first = await f.add(
      "2026-10-01T12:00:00.000001Z",
      "11111111-1111-4111-8111-111111111111",
    );
    const early = await f.add("2026-09-01T12:00:00Z");
    const later = await f.add("2026-10-01T12:00:00.1Z");
    const response = await f.get();
    assert.equal(response.statusCode, 200, response.body);
    const body = response.json();
    assert.equal(body.installationId, f.id);
    assert.equal(body.spotId, f.spot);
    assert.equal(body.referenceObservationId, f.base.observationId);
    assert.deepEqual(
      body.observations.map((o: { observationId: string }) => o.observationId),
      [early, f.base.observationId, first, second, later],
    );
    assert.equal(body.nextCursor, null);
    assert.deepEqual(body.observations[1].image, f.base.image);
    const raw = await f.pool.query(
      "SELECT to_char(received_at AT TIME ZONE 'UTC','YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\"') AS timestamp FROM observations WHERE observation_id=$1",
      [first],
    );
    assert.equal(body.observations[2].receivedAt, raw.rows[0].timestamp);
    const page = await f.get("?limit=2");
    assert.equal(page.json().nextCursor, f.base.observationId);
    const next = await f.get(`?limit=2&after=${f.base.observationId}`);
    assert.deepEqual(
      next
        .json()
        .observations.map((o: { observationId: string }) => o.observationId),
      [first, second],
    );
    assert.equal(next.json().nextCursor, second);
    const last = await f.get(`?limit=2&after=${second}`);
    assert.equal(last.json().nextCursor, null);
    assert.equal(last.json().observations[0].observationId, later);
  } finally {
    await f.close();
  }
});
test("history excludes pending rows and other spots and discovers late uploads on refresh", async () => {
  const f = await setup();
  try {
    const other = randomUUID(),
      otherBase = manifest();
    await f.storage.save(other, otherBase, bytes);
    const pending = await f.add("2026-10-02T12:00:00Z");
    await f.pool.query(
      "UPDATE observations SET state='pending' WHERE observation_id=$1",
      [pending],
    );
    const first = await f.get("?limit=1");
    assert.equal(first.statusCode, 200);
    assert.deepEqual(
      first
        .json()
        .observations.map((o: { observationId: string }) => o.observationId),
      [f.base.observationId],
    );
    const late = await f.add("2026-09-02T12:00:00Z");
    const after = await f.get(`?after=${f.base.observationId}`);
    assert.deepEqual(after.json().observations, []);
    const refresh = await f.get();
    assert.deepEqual(
      refresh
        .json()
        .observations.map((o: { observationId: string }) => o.observationId),
      [late, f.base.observationId],
    );
    assert.equal(
      (await f.get(`?after=${otherBase.observationId}`)).statusCode,
      400,
    );
  } finally {
    await f.close();
  }
});
test("history rejects invalid queries and requires completed parent and installation", async () => {
  const f = await setup();
  try {
    for (const suffix of [
      "?limit=0",
      "?limit=201",
      "?limit=1.5",
      "?limit=NaN",
      "?limit=1&limit=2",
      "?after=no",
      "?unknown=1",
      `?after=${randomUUID()}`,
    ])
      assert.equal((await f.get(suffix)).statusCode, 400, suffix);
    assert.equal((await f.get("", randomUUID())).statusCode, 404);
    assert.equal((await f.get("", "invalid")).statusCode, 400);
    await f.pool.query(
      "UPDATE spot_baselines SET state='pending' WHERE spot_id=$1",
      [f.spot],
    );
    assert.equal((await f.get()).statusCode, 404);
    const denied = await f.app.inject({
      url: `/api/v1/spots/${f.spot}/observations`,
    });
    assert.equal(denied.statusCode, 400);
    const wrong = await f.app.inject({
      url: `/api/v1/spots/${f.spot}/observations`,
      headers: { "x-rewilding-installation": randomUUID() },
    });
    assert.equal(wrong.statusCode, 409);
  } finally {
    await f.close();
  }
});
