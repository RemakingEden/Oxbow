import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { test } from "node:test";
import { fixture, manifest, bytes } from "../../test/spot_fixture.js";
import { createApp } from "../app.js";
import { readConfig } from "../config.js";
import { PhotoFiles } from "./photo_files.js";
import { SpotStorage } from "./spot_storage.js";

function config(root: string) {
  return readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: "a".repeat(64),
    PHOTO_DIRECTORY: root,
  });
}
test("published feed returns public summaries on an administrator-only project", async () => {
  const f = await fixture();
  try {
    const storage = new SpotStorage(f.pool, new PhotoFiles(f.root));
    const spot = randomUUID(),
      metadata = manifest();
    await storage.save(spot, metadata, bytes);
    const app = await createApp(f.pool, config(f.root));
    const result = await app.inject({
      url: "/api/v1/spots",
      headers: { "x-rewilding-installation": f.id },
    });
    assert.equal(result.statusCode, 200, result.body);
    assert.deepEqual(result.json(), {
      installationId: f.id,
      spots: [
        {
          spotId: spot,
          observationId: metadata.observationId,
          name: metadata.name,
          position: { latitude: 54, longitude: -2 },
          capturedAt: metadata.capturedAt,
          image: metadata.image,
        },
      ],
      nextCursor: null,
    });
    assert.ok(!result.body.includes("staged_name"));
    assert.ok(!result.body.includes("cameraName"));
    await app.close();
  } finally {
    await f.close();
  }
});
test("feed paginates deterministically without duplicates and omits pending baselines", async () => {
  const f = await fixture();
  class Interrupted extends PhotoFiles {
    override async publish() {
      throw new Error("interrupted");
    }
  }
  try {
    const storage = new SpotStorage(f.pool, new PhotoFiles(f.root));
    const ids = [randomUUID(), randomUUID(), randomUUID()].sort();
    for (const id of ids) await storage.save(id, manifest(), bytes);
    await assert.rejects(
      new SpotStorage(f.pool, new Interrupted(f.root)).save(
        randomUUID(),
        manifest(),
        bytes,
      ),
    );
    const app = await createApp(f.pool, config(f.root));
    let after: string | undefined;
    const found: string[] = [];
    for (let page = 0; page < 3; page++) {
      const response = await app.inject({
        url: "/api/v1/spots?limit=1" + (after ? "&after=" + after : ""),
        headers: { "x-rewilding-installation": f.id },
      });
      assert.equal(response.statusCode, 200, response.body);
      const body = response.json();
      assert.equal(body.spots.length, 1);
      found.push(body.spots[0].spotId);
      assert.equal(body.nextCursor, page < 2 ? ids[page] : null);
      after = body.nextCursor;
    }
    assert.deepEqual(found, ids);
    await app.close();
  } finally {
    await f.close();
  }
});
test("feed rejects missing/wrong identity and malformed pagination without leaking data", async () => {
  const f = await fixture();
  try {
    const app = await createApp(f.pool, config(f.root));
    assert.equal((await app.inject("/api/v1/spots")).statusCode, 400);
    assert.equal(
      (
        await app.inject({
          url: "/api/v1/spots",
          headers: { "x-rewilding-installation": randomUUID() },
        })
      ).statusCode,
      409,
    );
    for (const query of [
      "limit=0",
      "limit=201",
      "limit=1.5",
      "limit=abc",
      "after=wrong",
      "limit=1&limit=2",
      "other=1",
    ]) {
      const result = await app.inject({
        url: "/api/v1/spots?" + query,
        headers: { "x-rewilding-installation": f.id },
      });
      assert.equal(result.statusCode, 400, result.body);
    }
    assert.deepEqual(
      (
        await app.inject({
          url: "/api/v1/spots",
          headers: { "x-rewilding-installation": f.id },
        })
      ).json(),
      { installationId: f.id, spots: [], nextCursor: null },
    );
    await app.close();
  } finally {
    await f.close();
  }
});
