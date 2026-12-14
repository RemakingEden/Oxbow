import assert from "node:assert/strict";
import { createHash, randomUUID } from "node:crypto";
import test from "node:test";
import { createApp } from "../app.js";
import { readConfig } from "../config.js";
import { fixture, manifest, bytes } from "../../test/spot_fixture.js";
import { PhotoFlagged, type PhotoModeration } from "./photo_moderation.js";

function multipart(metadata: unknown) {
  const boundary = "moderation-test";
  return {
    headers: { "content-type": `multipart/form-data; boundary=${boundary}` },
    payload: Buffer.concat([
      Buffer.from(
        `--${boundary}\r\nContent-Disposition: form-data; name="metadata"\r\n\r\n${JSON.stringify(metadata)}\r\n--${boundary}\r\nContent-Disposition: form-data; name="image"; filename="photo.jpg"\r\nContent-Type: image/jpeg\r\n\r\n`,
      ),
      bytes,
      Buffer.from(`\r\n--${boundary}--\r\n`),
    ]),
  };
}

test("flagged visitor photos are neither staged nor published; admins bypass moderation", async () => {
  const f = await fixture();
  const settings = readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: "a".repeat(64),
    PHOTO_DIRECTORY: f.root,
    ALLOW_VISITOR_SPOT_CREATION: "true",
  });
  let checks = 0;
  const moderation: PhotoModeration = {
    async check() {
      checks++;
      throw new PhotoFlagged();
    },
  };
  const app = await createApp(
    f.pool,
    settings,
    undefined,
    undefined,
    undefined,
    moderation,
  );
  const visitor = { "x-rewilding-installation": f.id };
  const admin = { ...visitor, authorization: `Bearer ${"a".repeat(64)}` };
  try {
    const spotId = randomUUID();
    const direct = multipart(manifest());
    const rejected = await app.inject({
      method: "PUT",
      url: `/api/v1/spots/${spotId}`,
      ...direct,
      headers: { ...direct.headers, ...visitor },
    });
    assert.equal(rejected.statusCode, 422, rejected.body);
    assert.equal(rejected.json().code, "photo_flagged");
    assert.equal(
      (await f.pool.query("SELECT 1 FROM observations")).rowCount,
      0,
    );

    const reviewId = randomUUID();
    const review = multipart({
      captureId: randomUUID(),
      spotId: randomUUID(),
      image: {
        checksum: createHash("sha256").update(bytes).digest("hex"),
        length: bytes.length,
        mediaType: "image/jpeg",
      },
    });
    const staged = await app.inject({
      method: "PUT",
      url: `/api/v1/staged-photos/${reviewId}`,
      ...review,
      headers: { ...review.headers, ...visitor },
    });
    assert.equal(staged.statusCode, 422, staged.body);
    assert.equal(
      (
        await f.pool.query("SELECT 1 FROM review_stages WHERE review_id=$1", [
          reviewId,
        ])
      ).rowCount,
      0,
    );

    const accepted = await app.inject({
      method: "PUT",
      url: `/api/v1/spots/${spotId}`,
      ...direct,
      headers: { ...direct.headers, ...admin },
    });
    assert.equal(accepted.statusCode, 200, accepted.body);
    assert.equal(checks, 2);
  } finally {
    await app.close();
    await f.close();
  }
});

test("a visitor cannot promote an administrator-staged photo without moderation", async () => {
  const f = await fixture();
  const settings = readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: "a".repeat(64),
    PHOTO_DIRECTORY: f.root,
    ALLOW_VISITOR_SPOT_CREATION: "true",
  });
  const moderation: PhotoModeration = {
    async check() {
      throw new PhotoFlagged();
    },
  };
  const app = await createApp(
    f.pool,
    settings,
    undefined,
    undefined,
    undefined,
    moderation,
  );
  const visitor = { "x-rewilding-installation": f.id };
  const admin = { ...visitor, authorization: `Bearer ${"a".repeat(64)}` };
  const capture = manifest();
  const spotId = randomUUID();
  const reviewId = randomUUID();
  const review = multipart({
    captureId: capture.observationId,
    spotId,
    image: capture.image,
  });
  try {
    const staged = await app.inject({
      method: "PUT",
      url: `/api/v1/staged-photos/${reviewId}`,
      ...review,
      headers: { ...review.headers, ...admin },
    });
    assert.equal(staged.statusCode, 200, staged.body);
    const confirm = await app.inject({
      method: "POST",
      url: `/api/v1/staged-photos/${reviewId}/confirm`,
      headers: visitor,
      payload: { spotId, metadata: capture },
    });
    assert.equal(confirm.statusCode, 422, confirm.body);
    assert.equal(confirm.json().code, "photo_flagged");
    assert.equal(
      (
        await f.pool.query(
          "SELECT state FROM review_stages WHERE review_id=$1",
          [reviewId],
        )
      ).rows[0]?.state,
      "canceled",
    );
    assert.equal(
      (await f.pool.query("SELECT 1 FROM observations")).rowCount,
      0,
    );
  } finally {
    await app.close();
    await f.close();
  }
});
