import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import sharp from "sharp";
import { MemoryS3 } from "../../test/memory_s3.js";
import { FilesystemDerivedStorage } from "./derived_storage.js";
import { S3DerivedStorage } from "./s3_derived_storage.js";

const relativePath =
  "stabilised/11111111-1111-4111-8111-111111111111/22222222-2222-4222-8222-222222222222/sift_similarity/2/1/33333333-3333-4333-8333-333333333333.png";

async function png(): Promise<Buffer> {
  return sharp({
    create: { width: 2, height: 2, channels: 4, background: "red" },
  })
    .png()
    .toBuffer();
}

test("S3 derived image survives a storage restart and refuses conflicting retries", async () => {
  const s3 = new MemoryS3();
  const first = new S3DerivedStorage(s3.asClient(), "arta-test-photos");
  const bytes = await png();
  const checksum = createHash("sha256").update(bytes).digest("hex");
  await first.put(relativePath, bytes, checksum);
  await first.put(relativePath, bytes, checksum);
  const second = new S3DerivedStorage(s3.asClient(), "arta-test-photos");
  assert.deepEqual(
    await second.get(relativePath, checksum, bytes.length),
    bytes,
  );
  await assert.rejects(
    second.put(relativePath, Buffer.concat([bytes, bytes]), checksum),
  );
  assert.deepEqual(s3.objects.get(relativePath), bytes);
});

test("S3 rejects corrupt derived data and failed writes never publish", async () => {
  const s3 = new MemoryS3();
  const storage = new S3DerivedStorage(s3.asClient(), "arta-test-photos");
  const bytes = await png();
  const checksum = createHash("sha256").update(bytes).digest("hex");
  await assert.rejects(storage.put("../outside.png", bytes, checksum));
  await assert.rejects(
    storage.put(relativePath, Buffer.from("not a PNG"), checksum),
  );
  s3.failNextPut = true;
  await assert.rejects(storage.put(relativePath, bytes, checksum));
  assert.equal(s3.objects.has(relativePath), false);
  await storage.put(relativePath, bytes, checksum);
  s3.objects.set(relativePath, Buffer.from("damaged"));
  await assert.rejects(storage.get(relativePath, checksum, bytes.length));
});

test("filesystem derived image survives restart and verifies bytes", async () => {
  const root = await mkdtemp(join(tmpdir(), "arta-derived-"));
  try {
    const bytes = await png();
    const checksum = createHash("sha256").update(bytes).digest("hex");
    await new FilesystemDerivedStorage(root).put(relativePath, bytes, checksum);
    const restarted = new FilesystemDerivedStorage(root);
    assert.deepEqual(
      await restarted.get(relativePath, checksum, bytes.length),
      bytes,
    );
    await assert.rejects(
      restarted.get(relativePath, "0".repeat(64), bytes.length),
    );
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test("spot cleanup removes all derived keys under its prefix and preserves other spots", async () => {
  const spotId = "11111111-1111-4111-8111-111111111111";
  const otherPath = relativePath.replace(
    spotId,
    "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
  );
  const bytes = await png();
  const checksum = createHash("sha256").update(bytes).digest("hex");
  const s3 = new MemoryS3();
  const remote = new S3DerivedStorage(s3.asClient(), "arta-test-photos");
  await remote.put(relativePath, bytes, checksum);
  await remote.put(otherPath, bytes, checksum);
  await remote.removeSpot(spotId);
  assert.equal(s3.objects.has(relativePath), false);
  assert.equal(s3.objects.has(otherPath), true);

  const root = await mkdtemp(join(tmpdir(), "arta-derived-purge-"));
  try {
    const local = new FilesystemDerivedStorage(root);
    await local.put(relativePath, bytes, checksum);
    await local.put(otherPath, bytes, checksum);
    await local.removeSpot(spotId);
    await assert.rejects(local.get(relativePath, checksum, bytes.length));
    assert.deepEqual(await local.get(otherPath, checksum, bytes.length), bytes);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});

test("photograph cleanup removes only one observation's derived images", async () => {
  const spotId = "11111111-1111-4111-8111-111111111111";
  const observationId = "22222222-2222-4222-8222-222222222222";
  const otherPath = relativePath.replace(
    observationId,
    "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
  );
  const bytes = await png();
  const checksum = createHash("sha256").update(bytes).digest("hex");
  const remoteBucket = new MemoryS3();
  const remote = new S3DerivedStorage(
    remoteBucket.asClient(),
    "arta-test-photos",
  );
  await remote.put(relativePath, bytes, checksum);
  await remote.put(otherPath, bytes, checksum);
  await remote.removeObservation(spotId, observationId);
  assert.equal(remoteBucket.objects.has(relativePath), false);
  assert.equal(remoteBucket.objects.has(otherPath), true);

  const root = await mkdtemp(join(tmpdir(), "arta-derived-observation-"));
  try {
    const local = new FilesystemDerivedStorage(root);
    await local.put(relativePath, bytes, checksum);
    await local.put(otherPath, bytes, checksum);
    await local.removeObservation(spotId, observationId);
    await assert.rejects(local.get(relativePath, checksum, bytes.length));
    assert.deepEqual(await local.get(otherPath, checksum, bytes.length), bytes);
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});
