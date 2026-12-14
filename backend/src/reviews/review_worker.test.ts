import assert from "node:assert/strict";
import { createHash, randomUUID } from "node:crypto";
import test from "node:test";
import { fixture, manifest, bytes } from "../../test/spot_fixture.js";
import { PhotoFiles } from "../spots/photo_files.js";
import { SpotStorage } from "../spots/spot_storage.js";
import { ReviewFiles } from "./review_files.js";
import { ReviewStore } from "./review_store.js";
import { ReviewWorker } from "./review_worker.js";

test("review worker records rejection and leaves originals untouched", async () => {
  const f = await fixture();
  const photoFiles = new PhotoFiles(f.root);
  const baseline = manifest();
  const spotId = randomUUID();
  await new SpotStorage(f.pool, photoFiles).save(spotId, baseline, bytes);
  const reviewFiles = new ReviewFiles(f.root);
  const store = new ReviewStore(f.pool, reviewFiles, ["sift_similarity"]);
  const id = randomUUID();
  await store.stage(
    id,
    f.id,
    {
      captureId: randomUUID(),
      spotId,
      referenceObservationId: baseline.observationId,
      image: {
        checksum: createHash("sha256").update(bytes).digest("hex"),
        length: bytes.length,
        mediaType: "image/jpeg",
      },
    },
    bytes,
  );
  const calls: string[] = [];
  const worker = new ReviewWorker(
    f.pool,
    photoFiles,
    reviewFiles,
    async (_reference, _source, method) => {
      calls.push(method);
      return { status: "rejected", code: "insufficient_matches" };
    },
  );
  try {
    assert.equal(await worker.processNext(), true);
    assert.deepEqual(calls, ["sift_similarity"]);
    assert.deepEqual(await store.status(id, f.id), {
      state: "ready",
      methods: [
        {
          method: "sift_similarity",
          status: "rejected",
          code: "insufficient_matches",
        },
      ],
    });
    assert.deepEqual(
      await photoFiles.original(baseline.observationId, baseline.image),
      bytes,
    );
  } finally {
    await f.close();
  }
});

test("canceling a claimed review prevents a late result", async () => {
  const f = await fixture();
  const photoFiles = new PhotoFiles(f.root);
  const baseline = manifest();
  const spotId = randomUUID();
  await new SpotStorage(f.pool, photoFiles).save(spotId, baseline, bytes);
  const reviewFiles = new ReviewFiles(f.root);
  const store = new ReviewStore(f.pool, reviewFiles, ["sift_similarity"]);
  const id = randomUUID();
  await store.stage(
    id,
    f.id,
    {
      captureId: randomUUID(),
      spotId,
      referenceObservationId: baseline.observationId,
      image: {
        checksum: createHash("sha256").update(bytes).digest("hex"),
        length: bytes.length,
        mediaType: "image/jpeg",
      },
    },
    bytes,
  );
  const worker = new ReviewWorker(f.pool, photoFiles, reviewFiles, async () => {
    await store.cancel(id, f.id);
    return { status: "rejected", code: "insufficient_matches" };
  });
  try {
    assert.equal(await worker.processNext(), true);
    await assert.rejects(store.status(id, f.id));
    const rows = await f.pool.query(
      "SELECT count(*)::integer AS total FROM review_methods WHERE review_id=$1",
      [id],
    );
    assert.equal(rows.rows[0].total, 0);
  } finally {
    await f.close();
  }
});
