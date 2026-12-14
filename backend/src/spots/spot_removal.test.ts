import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { test } from "node:test";
import { createApp } from "../app.js";
import { readConfig } from "../config.js";
import { fixture, manifest, bytes } from "../../test/spot_fixture.js";
import { PhotoFiles } from "./photo_files.js";
import { SpotStorage } from "./spot_storage.js";

test("administrator removal hides public reads, retains private detail, and restores", async () => {
  const f = await fixture();
  const secret = "a".repeat(64);
  const app = await createApp(
    f.pool,
    readConfig({
      DATABASE_URL: "postgres://localhost/test",
      ADMIN_SECRET: secret,
      PHOTO_DIRECTORY: f.root,
      SPOT_REMOVAL_DAYS: "30",
    }),
  );
  try {
    const spotId = randomUUID();
    const metadata = manifest();
    const storage = new SpotStorage(f.pool, new PhotoFiles(f.root));
    await storage.save(spotId, metadata, bytes);
    const visitor = { "x-rewilding-installation": f.id };
    const admin = { ...visitor, authorization: `Bearer ${secret}` };
    const removalUrl = `/api/v1/admin/spots/${spotId}/remove`;
    assert.equal(
      (await app.inject({ method: "POST", url: removalUrl, headers: visitor }))
        .statusCode,
      403,
    );
    const marked = await app.inject({
      method: "POST",
      url: removalUrl,
      headers: admin,
    });
    assert.equal(marked.statusCode, 200, marked.body);
    assert.equal(marked.json().spotId, spotId);
    const days =
      (Date.parse(marked.json().purgeAfter) -
        Date.parse(marked.json().recycledAt)) /
      86400000;
    assert.ok(Math.abs(days - 30) < 0.001);
    assert.deepEqual(
      (await app.inject({ url: "/api/v1/spots", headers: visitor })).json()
        .spots,
      [],
    );
    assert.equal(
      (await app.inject({ url: `/api/v1/spots/${spotId}`, headers: visitor }))
        .statusCode,
      404,
    );
    assert.equal(
      (
        await app.inject({
          url: `/api/v1/spots/${spotId}/observations`,
          headers: visitor,
        })
      ).statusCode,
      404,
    );
    assert.equal(
      (
        await app.inject({
          url: `/api/v1/observations/${metadata.observationId}/image`,
          headers: visitor,
        })
      ).statusCode,
      404,
    );
    assert.equal(
      (await app.inject({ url: `/api/v1/spots/${spotId}`, headers: admin }))
        .statusCode,
      200,
    );
    const listed = await app.inject({
      url: "/api/v1/admin/removed-spots",
      headers: admin,
    });
    assert.deepEqual(
      listed.json().spots.map((spot: { spotId: string }) => spot.spotId),
      [spotId],
    );
    assert.equal(
      (
        await app.inject({ method: "POST", url: removalUrl, headers: admin })
      ).json().recycledAt,
      marked.json().recycledAt,
    );
    const restored = await app.inject({
      method: "POST",
      url: `/api/v1/admin/spots/${spotId}/restore`,
      headers: admin,
    });
    assert.equal(restored.statusCode, 200, restored.body);
    assert.equal(
      (await app.inject({ url: "/api/v1/spots", headers: visitor })).json()
        .spots.length,
      1,
    );
  } finally {
    await app.close();
    await f.close();
  }
});

test("immediate purge removes marked map entry and cannot be restored", async () => {
  const f = await fixture();
  const secret = "a".repeat(64);
  const app = await createApp(
    f.pool,
    readConfig({
      DATABASE_URL: "postgres://localhost/test",
      ADMIN_SECRET: secret,
      PHOTO_DIRECTORY: f.root,
    }),
  );
  try {
    const spotId = randomUUID();
    await new SpotStorage(f.pool, new PhotoFiles(f.root)).save(
      spotId,
      manifest(),
      bytes,
    );
    const headers = {
      "x-rewilding-installation": f.id,
      authorization: `Bearer ${secret}`,
    };
    const call = (action: string) =>
      app.inject({
        method: "POST",
        url: `/api/v1/admin/spots/${spotId}/${action}`,
        headers,
      });
    assert.equal((await call("remove")).statusCode, 200);
    assert.equal((await call("purge")).statusCode, 200);
    assert.equal((await call("purge")).statusCode, 200);
    assert.equal((await call("restore")).statusCode, 410);
    assert.deepEqual(
      (await app.inject({ url: "/api/v1/admin/removed-spots", headers })).json()
        .spots,
      [],
    );
  } finally {
    await app.close();
    await f.close();
  }
});
