import assert from "node:assert/strict";
import { createHash, randomUUID } from "node:crypto";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { PhotoFiles } from "./photo_files.js";

test("review promotion stages verified bytes without depending on a review path", async () => {
  const directory = await mkdtemp(join(tmpdir(), "arta-review-promotion-"));
  const bytes = Buffer.from([255, 216, 255, 224, 1, 2, 3, 255, 217]);
  const image = {
    checksum: createHash("sha256").update(bytes).digest("hex"),
    length: bytes.length,
    mediaType: "image/jpeg" as const,
  };
  const photos = new PhotoFiles(directory);
  try {
    const stage = await photos.stageFromReview(randomUUID(), bytes, image);
    const observationId = randomUUID();
    await photos.publish(stage, observationId, image);
    assert.deepEqual(await photos.original(observationId, image), bytes);
  } finally {
    await rm(directory, { recursive: true, force: true });
  }
});
