import assert from "node:assert/strict";
import { createHash, randomUUID } from "node:crypto";
import { mkdir, readFile, utimes, writeFile } from "node:fs/promises";
import { join } from "node:path";
import test from "node:test";
import { fixture, bytes } from "../../test/spot_fixture.js";
import { ReviewFiles } from "./review_files.js";
import { ReviewStore } from "./review_store.js";
import { removeExpiredReviews } from "./review_cleanup.js";
import { UploadQuota } from "../limits/upload_quota.js";

test("expiry frees the quota slot of an unpromoted review", async () => {
  const f = await fixture();
  const files = new ReviewFiles(f.root);
  const store = new ReviewStore(f.pool, files);
  const quota = new UploadQuota({ projectDailyUploadCount: 1 });
  const reviewId = randomUUID();
  const captureId = randomUUID();
  const spotId = randomUUID();
  const image = {
    checksum: createHash("sha256").update(bytes).digest("hex"),
    length: bytes.length,
    mediaType: "image/jpeg" as const,
  };
  try {
    await quota.reserve(f.pool, {
      captureId,
      spotId,
      checksum: image.checksum,
      imageBytes: image.length,
      reviewId,
    });
    await store.stage(reviewId, f.id, { captureId, spotId, image }, bytes);
    await f.pool.query(
      "UPDATE review_stages SET expires_at=$2 WHERE review_id=$1",
      [reviewId, new Date(0)],
    );
    await removeExpiredReviews(f.pool, files, new Date());
    await quota.reserve(f.pool, {
      captureId: randomUUID(),
      spotId,
      checksum: image.checksum,
      imageBytes: image.length,
    });
  } finally {
    await f.close();
  }
});

test("expiry removes staged files and rows while preserving published originals", async () => {
  const f = await fixture();
  const files = new ReviewFiles(f.root);
  const store = new ReviewStore(f.pool, files);
  const id = randomUUID();
  const publishedId = randomUUID();
  await store.stage(
    id,
    f.id,
    {
      captureId: randomUUID(),
      spotId: randomUUID(),
      image: {
        checksum: createHash("sha256").update(bytes).digest("hex"),
        length: bytes.length,
        mediaType: "image/jpeg",
      },
    },
    bytes,
  );
  const originalPath = join(f.root, "originals", `${publishedId}.jpg`);
  await mkdir(join(f.root, "originals"), { recursive: true });
  await writeFile(originalPath, bytes);
  await f.pool.query(
    "UPDATE review_stages SET expires_at=$2 WHERE review_id=$1",
    [id, new Date(0)],
  );
  try {
    assert.equal(await removeExpiredReviews(f.pool, files, new Date()), 1);
    await assert.rejects(readFile(files.path(id)), { code: "ENOENT" });
    assert.deepEqual(await readFile(originalPath), bytes);
    assert.equal(
      (
        await f.pool.query(
          "SELECT count(*)::integer AS total FROM review_stages WHERE review_id=$1",
          [id],
        )
      ).rows[0].total,
      0,
    );
  } finally {
    await f.close();
  }
});

test("expiry clears an abandoned part file without touching fresh stage files", async () => {
  const f = await fixture();
  const files = new ReviewFiles(f.root);
  await files.initialize();
  const oldPart = join(f.root, "staging", "reviews", `${randomUUID()}.part`);
  const freshPart = join(f.root, "staging", "reviews", `${randomUUID()}.part`);
  await writeFile(oldPart, bytes);
  await writeFile(freshPart, bytes);
  await utimes(oldPart, new Date(0), new Date(0));
  try {
    await removeExpiredReviews(f.pool, files, new Date());
    await assert.rejects(readFile(oldPart), { code: "ENOENT" });
    assert.deepEqual(await readFile(freshPart), bytes);
  } finally {
    await f.close();
  }
});
