import assert from "node:assert/strict";
import { createHash, randomUUID } from "node:crypto";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { readConfig } from "../config.js";
import { createStorage } from "./create_storage.js";

test("the default storage factory preserves an original and a staged review", async () => {
  const directory = await mkdtemp(join(tmpdir(), "arta-storage-factory-"));
  const bytes = Buffer.from([255, 216, 255, 224, 1, 2, 3, 255, 217]);
  const image = {
    checksum: createHash("sha256").update(bytes).digest("hex"),
    length: bytes.length,
    mediaType: "image/jpeg" as const,
  };
  try {
    const config = readConfig({
      DATABASE_URL: "postgres://localhost/arta",
      ADMIN_SECRET: "a".repeat(64),
      PHOTO_DIRECTORY: directory,
    });
    const { photos, reviews } = createStorage(config);
    const observationId = randomUUID();
    const reviewId = randomUUID();
    const stage = await photos.stage(bytes);
    await photos.publish(stage, observationId, image);
    await reviews.put(reviewId, bytes, image);
    assert.deepEqual(await photos.original(observationId, image), bytes);
    assert.deepEqual(await reviews.verified(reviewId, image), bytes);
  } finally {
    await rm(directory, { recursive: true, force: true });
  }
});
