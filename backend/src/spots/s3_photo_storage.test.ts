import assert from "node:assert/strict";
import { createHash, randomUUID } from "node:crypto";
import test from "node:test";
import { bytes, fixture, manifest } from "../../test/spot_fixture.js";
import { MemoryS3 } from "../../test/memory_s3.js";
import { SpotStorage } from "./spot_storage.js";
import { S3PhotoStorage } from "./s3_photo_storage.js";

function storage(s3: MemoryS3): S3PhotoStorage {
  return new S3PhotoStorage(s3.asClient(), "arta-test-photos");
}

function facts(imageBytes: Buffer) {
  return {
    checksum: createHash("sha256").update(imageBytes).digest("hex"),
    length: imageBytes.length,
    mediaType: "image/jpeg" as const,
  };
}

test("S3 publishes the exact original and an identical retry keeps it", async () => {
  const s3 = new MemoryS3();
  const photos = storage(s3);
  const id = randomUUID();
  const stage = await photos.stage(bytes);
  await photos.publish(stage, id, facts(bytes));
  await photos.publish(stage, id, facts(bytes));
  assert.deepEqual(await photos.original(id, facts(bytes)), bytes);
  assert.deepEqual(s3.objects.get(`originals/${id}.jpg`), bytes);
});

test("S3 never overwrites an original with different bytes", async () => {
  const s3 = new MemoryS3();
  const photos = storage(s3);
  const id = randomUUID();
  await photos.publish(await photos.stage(bytes), id, facts(bytes));
  const changed = Buffer.from([255, 216, 255, 224, 4, 5, 6, 255, 217]);
  await assert.rejects(
    photos.publish(await photos.stage(changed), id, facts(changed)),
  );
  assert.deepEqual(await photos.original(id, facts(bytes)), bytes);
});

test("S3 upload failure leaves staging available for retry", async () => {
  const s3 = new MemoryS3();
  const photos = storage(s3);
  const id = randomUUID();
  const stage = await photos.stage(bytes);
  s3.failNextPut = true;
  await assert.rejects(photos.publish(stage, id, facts(bytes)));
  await photos.publish(stage, id, facts(bytes));
  assert.deepEqual(await photos.original(id, facts(bytes)), bytes);
});

test("database recovery after S3 publication returns the same original and receipt", async () => {
  const installation = await fixture();
  const s3 = new MemoryS3();
  class InterruptedStorage extends S3PhotoStorage {
    override async publish(
      stage: string,
      id: string,
      image: ReturnType<typeof facts>,
    ) {
      await super.publish(stage, id, image);
      throw new Error("Interrupted after S3 publish");
    }
  }
  try {
    const spotId = randomUUID();
    const metadata = manifest();
    await assert.rejects(
      new SpotStorage(
        installation.pool,
        new InterruptedStorage(s3.asClient(), "arta-test-photos"),
      ).save(spotId, metadata, bytes),
    );
    const recovered = new SpotStorage(installation.pool, storage(s3));
    await recovered.reconcile();
    const receipt = await recovered.save(spotId, metadata, bytes);
    assert.equal(receipt.observationId, metadata.observationId);
    assert.deepEqual(
      (await recovered.getImage(metadata.observationId)).bytes,
      bytes,
    );
    assert.deepEqual(await recovered.save(spotId, metadata, bytes), receipt);
  } finally {
    await installation.close();
  }
});
