import assert from "node:assert/strict";
import { createHash, randomUUID } from "node:crypto";
import test from "node:test";
import { MemoryS3 } from "../../test/memory_s3.js";
import { bytes, fixture, manifest } from "../../test/spot_fixture.js";
import { createApp } from "../app.js";
import { readConfig } from "../config.js";
import { S3PhotoStorage } from "../spots/s3_photo_storage.js";
import { removeExpiredReviews } from "./review_cleanup.js";
import { ReviewStore } from "./review_store.js";
import { S3ReviewStorage } from "./s3_review_storage.js";
import { S3ReviewWorker } from "./s3_review_worker.js";
import { S3DerivedStorage } from "../stabilisation/s3_derived_storage.js";
import { SpotStorage } from "../spots/spot_storage.js";
import { writeFile } from "node:fs/promises";

const testContributor = randomUUID();
const bucket = "arta-test-photos";
const alignedPng = Buffer.from(
  "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLttAAAAABJRU5ErkJggg==",
  "base64",
);

test("S3 review worker stores an alignment result and promotion retains it", async () => {
  const installation = await fixture();
  const s3 = new MemoryS3();
  const photos = new S3PhotoStorage(s3.asClient(), bucket);
  const reviews = new S3ReviewStorage(s3.asClient(), bucket);
  const derived = new S3DerivedStorage(s3.asClient(), bucket);
  const config = readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: "a".repeat(64),
    PHOTO_STORAGE: "s3",
    S3_BUCKET: bucket,
    AWS_REGION: "eu-west-2",
    STABILISATION_ENABLED: "true",
    STABILISATION_METHODS: "sift_similarity",
  });
  const store = new ReviewStore(
    installation.pool,
    reviews,
    ["sift_similarity"],
    derived,
  );
  try {
    const spotId = randomUUID();
    const baseline = manifest();
    await new SpotStorage(installation.pool, photos, config.stabilisation).save(
      spotId,
      baseline,
      bytes,
    );
    const repeat = {
      ...manifest(),
      name: baseline.name,
      position: null,
      referenceObservationId: baseline.observationId,
      spotPosition: {
        latitude: baseline.position.latitude,
        longitude: baseline.position.longitude,
      },
      locationStatus: "unavailable",
    };
    const reviewId = randomUUID();
    await store.stage(
      reviewId,
      installation.id,
      {
        captureId: repeat.observationId,
        spotId,
        referenceObservationId: baseline.observationId,
        image: repeat.image,
      },
      bytes,
    );
    const worker = new S3ReviewWorker(
      installation.pool,
      photos,
      reviews,
      async (_reference, _source, _method, output) => {
        await writeFile(output, alignedPng);
        return {
          status: "succeeded",
          coverage: 0.9,
          diagnostics: {
            matrix: [
              [1, 0, 0],
              [0, 1, 0],
              [0, 0, 1],
            ],
          },
        };
      },
    );
    assert.equal(await worker.processNext(), true);
    assert.equal(
      (await store.status(reviewId, installation.id)).methods[0]?.status,
      "succeeded",
    );
    const receipt = await store.promote(
      reviewId,
      installation.id,
      spotId,
      repeat,
      true,
      photos,
      new SpotStorage(installation.pool, photos, config.stabilisation),
    );
    assert.equal(receipt.observationId, repeat.observationId);
    const work = await installation.pool.query<{
      output_path: string;
      output_checksum: string;
      output_length: number;
    }>(
      "SELECT output_path, output_checksum, output_length FROM stabilisation_work WHERE observation_id=$1 AND status='succeeded'",
      [repeat.observationId],
    );
    assert.equal(work.rowCount, 1);
    assert.deepEqual(
      await derived.get(
        work.rows[0]!.output_path,
        work.rows[0]!.output_checksum,
        work.rows[0]!.output_length,
      ),
      alignedPng,
    );
    assert.equal(
      [...s3.objects.keys()].some((key) =>
        key.startsWith(`reviews/${reviewId}/`),
      ),
      false,
    );
  } finally {
    await installation.close();
  }
});

function imageFacts(imageBytes: Buffer) {
  return {
    checksum: createHash("sha256").update(imageBytes).digest("hex"),
    length: imageBytes.length,
    mediaType: "image/jpeg" as const,
  };
}

function settings() {
  return readConfig({
    DATABASE_URL: "postgres://localhost/test",
    ADMIN_SECRET: "a".repeat(64),
    PHOTO_STORAGE: "s3",
    S3_BUCKET: bucket,
    AWS_REGION: "eu-west-2",
    ALLOW_VISITOR_SPOT_CREATION: "true",
  });
}

function multipart(spotId: string, observationId: string) {
  const boundary = "arta-s3-review-test";
  const metadata = {
    captureId: observationId,
    spotId,
    image: imageFacts(bytes),
  };
  return {
    headers: {
      "x-oxbow-contributor": testContributor,
      "content-type": `multipart/form-data; boundary=${boundary}`,
    },
    payload: Buffer.concat([
      Buffer.from(
        `--${boundary}\r\nContent-Disposition: form-data; name="metadata"\r\n\r\n${JSON.stringify(metadata)}\r\n--${boundary}\r\nContent-Disposition: form-data; name="image"; filename="photo.jpg"\r\nContent-Type: image/jpeg\r\n\r\n`,
      ),
      bytes,
      Buffer.from(`\r\n--${boundary}--\r\n`),
    ]),
  };
}

test("S3 review staging verifies exact bytes and rejects conflicting reuse", async () => {
  const s3 = new MemoryS3();
  const reviews = new S3ReviewStorage(s3.asClient(), bucket);
  const id = randomUUID();
  await reviews.put(id, bytes, imageFacts(bytes));
  await reviews.put(id, bytes, imageFacts(bytes));
  assert.deepEqual(await reviews.verified(id, imageFacts(bytes)), bytes);
  const changed = Buffer.from([255, 216, 255, 224, 4, 5, 6, 255, 217]);
  await assert.rejects(reviews.put(id, changed, imageFacts(changed)));
  assert.deepEqual(await reviews.verified(id, imageFacts(bytes)), bytes);
  await reviews.remove(id);
  await assert.rejects(reviews.verified(id, imageFacts(bytes)));
});

test("S3 review write, read and delete errors are reported for retry", async () => {
  const s3 = new MemoryS3();
  const reviews = new S3ReviewStorage(s3.asClient(), bucket);
  const id = randomUUID();
  s3.failNextPut = true;
  await assert.rejects(reviews.put(id, bytes, imageFacts(bytes)));
  await reviews.put(id, bytes, imageFacts(bytes));
  s3.failNextGet = true;
  await assert.rejects(reviews.verified(id, imageFacts(bytes)));
  s3.failNextDelete = true;
  await assert.rejects(reviews.remove(id));
  await reviews.remove(id);
  await assert.rejects(reviews.verified(id, imageFacts(bytes)));
});

test("failed S3 expiry cleanup retains the row for a later retry", async () => {
  const installation = await fixture();
  const s3 = new MemoryS3();
  const reviews = new S3ReviewStorage(s3.asClient(), bucket);
  const id = randomUUID();
  const store = new ReviewStore(installation.pool, reviews);
  try {
    await store.stage(
      id,
      installation.id,
      {
        captureId: randomUUID(),
        spotId: randomUUID(),
        image: imageFacts(bytes),
      },
      bytes,
    );
    await installation.pool.query(
      "UPDATE review_stages SET expires_at=$2 WHERE review_id=$1",
      [id, new Date(0)],
    );
    s3.failNextDelete = true;
    await assert.rejects(
      removeExpiredReviews(installation.pool, reviews, new Date()),
    );
    const row = await installation.pool.query(
      "SELECT 1 FROM review_stages WHERE review_id=$1",
      [id],
    );
    assert.equal(row.rowCount, 1);
    assert.equal(
      await removeExpiredReviews(installation.pool, reviews, new Date()),
      1,
    );
    assert.equal(s3.objects.size, 0);
  } finally {
    await installation.close();
  }
});

test("S3 review survives an API restart and promotion retains one original", async () => {
  const installation = await fixture();
  const s3 = new MemoryS3();
  const photos = new S3PhotoStorage(s3.asClient(), bucket);
  const reviews = new S3ReviewStorage(s3.asClient(), bucket);
  const spotId = randomUUID();
  const metadata = manifest();
  const reviewId = randomUUID();
  const upload = multipart(spotId, metadata.observationId);
  const headers = {
    ...upload.headers,
    "x-rewilding-installation": installation.id,
  };
  const first = await createApp(installation.pool, settings(), photos, reviews);
  try {
    const staged = await first.inject({
      method: "PUT",
      url: `/api/v1/staged-photos/${reviewId}`,
      payload: upload.payload,
      headers,
    });
    assert.equal(staged.statusCode, 200, staged.body);
  } finally {
    await first.close();
  }
  const second = await createApp(
    installation.pool,
    settings(),
    photos,
    reviews,
  );
  try {
    const status = await second.inject({
      method: "GET",
      url: `/api/v1/staged-photos/${reviewId}/status`,
      headers: { "x-rewilding-installation": installation.id },
    });
    assert.equal(status.statusCode, 200, status.body);
    const confirm = () =>
      second.inject({
        method: "POST",
        url: `/api/v1/staged-photos/${reviewId}/confirm`,
        headers: {
          "x-oxbow-contributor": testContributor,
          "x-rewilding-installation": installation.id,
        },
        payload: { spotId, metadata },
      });
    const receipt = await confirm();
    assert.equal(receipt.statusCode, 200, receipt.body);
    assert.deepEqual((await confirm()).json(), receipt.json());
    assert.deepEqual(
      await photos.original(metadata.observationId, metadata.image),
      bytes,
    );
  } finally {
    await second.close();
    await installation.close();
  }
});

test("S3 cleanup removes expired review bytes and preserves live stages and originals", async () => {
  const installation = await fixture();
  const s3 = new MemoryS3();
  const reviews = new S3ReviewStorage(s3.asClient(), bucket);
  const photos = new S3PhotoStorage(s3.asClient(), bucket);
  const store = new ReviewStore(installation.pool, reviews);
  const expiredId = randomUUID();
  const liveId = randomUUID();
  const originalId = randomUUID();
  const reviewMetadata = {
    captureId: randomUUID(),
    spotId: randomUUID(),
    image: imageFacts(bytes),
  };
  try {
    await store.stage(expiredId, installation.id, reviewMetadata, bytes);
    await store.stage(
      liveId,
      installation.id,
      { ...reviewMetadata, captureId: randomUUID() },
      bytes,
    );
    await photos.publish(
      await photos.stage(bytes),
      originalId,
      imageFacts(bytes),
    );
    await installation.pool.query(
      "UPDATE review_stages SET expires_at=$2 WHERE review_id=$1",
      [expiredId, new Date(0)],
    );
    assert.equal(
      await removeExpiredReviews(installation.pool, reviews, new Date()),
      1,
    );
    await assert.rejects(reviews.verified(expiredId, imageFacts(bytes)));
    assert.deepEqual(await reviews.verified(liveId, imageFacts(bytes)), bytes);
    assert.deepEqual(
      await photos.original(originalId, imageFacts(bytes)),
      bytes,
    );
  } finally {
    await installation.close();
  }
});
