import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { test } from "node:test";
import { createApp } from "../app.js";
import { readConfig } from "../config.js";
import { fixture, manifest, bytes } from "../../test/spot_fixture.js";
import { PhotoFiles } from "./photo_files.js";
import { SpotStorage } from "./spot_storage.js";

const secret = "a".repeat(64);

test("description editing preserves original and rejects visitors and stale edits", async () => {
  const f = await fixture();
  const app = await createApp(
    f.pool,
    readConfig({
      DATABASE_URL: "postgres://localhost/test",
      ADMIN_SECRET: secret,
      PHOTO_DIRECTORY: f.root,
      ALLOW_VISITOR_SPOT_CREATION: "true",
    }),
  );
  try {
    const spotId = randomUUID();
    const metadata = {
      ...manifest(),
      descriptionMarkdown: "An **old oak** beside the path.",
    };
    const storage = new SpotStorage(f.pool, new PhotoFiles(f.root));
    const receipt = await storage.save(spotId, metadata, bytes);
    assert.deepEqual(await storage.save(spotId, metadata, bytes), receipt);
    const url = `/api/v1/spots/${spotId}/description`;
    const headers = { "x-rewilding-installation": f.id };
    const first = await app.inject({ url, headers });
    assert.equal(first.statusCode, 200, first.body);
    assert.deepEqual(first.json(), {
      installationId: f.id,
      spotId,
      descriptionMarkdown: metadata.descriptionMarkdown,
      revision: 0,
    });
    const update = {
      descriptionMarkdown: "A **mature** oak.",
      expectedRevision: 0,
    };
    assert.equal(
      (await app.inject({ method: "PUT", url, headers, payload: update }))
        .statusCode,
      403,
    );
    assert.equal(
      (
        await app.inject({
          method: "PUT",
          url,
          headers: {
            ...headers,
            authorization: `Bearer ${"b".repeat(64)}`,
          },
          payload: update,
        })
      ).statusCode,
      401,
    );
    const adminHeaders = { ...headers, authorization: `Bearer ${secret}` };
    const saved = await app.inject({
      method: "PUT",
      url,
      headers: adminHeaders,
      payload: update,
    });
    assert.equal(saved.statusCode, 200, saved.body);
    assert.equal(saved.json().revision, 1);
    assert.equal(saved.json().descriptionMarkdown, update.descriptionMarkdown);
    assert.equal(
      (
        await app.inject({
          method: "PUT",
          url,
          headers: adminHeaders,
          payload: update,
        })
      ).statusCode,
      409,
    );
    assert.equal(
      (
        await app.inject({
          method: "PUT",
          url,
          headers: adminHeaders,
          payload: {
            descriptionMarkdown: "x".repeat(4001),
            expectedRevision: 1,
          },
        })
      ).statusCode,
      400,
    );
    assert.equal(
      (
        await app.inject({
          url: `/api/v1/spots/${randomUUID()}/description`,
          headers,
        })
      ).statusCode,
      404,
    );
    assert.equal(
      (await storage.getSpot(spotId)).metadata.descriptionMarkdown,
      metadata.descriptionMarkdown,
    );
    assert.deepEqual(
      (await storage.getImage(metadata.observationId)).bytes,
      bytes,
    );
  } finally {
    await app.close();
    await f.close();
  }
});

test("old spot has an empty description and revision zero", async () => {
  const f = await fixture();
  try {
    const spotId = randomUUID();
    const storage = new SpotStorage(f.pool, new PhotoFiles(f.root));
    await storage.save(spotId, manifest(), bytes);
    assert.deepEqual(await storage.description(spotId), {
      installationId: f.id,
      spotId,
      descriptionMarkdown: "",
      revision: 0,
    });
  } finally {
    await f.close();
  }
});
