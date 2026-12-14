import assert from "node:assert/strict";
import { createHash, randomUUID } from "node:crypto";
import test from "node:test";
import sharp from "sharp";
import { DisplayImages } from "./display_images.js";

test("disabled conversion returns exactly the original bytes and facts", async () => {
  const bytes = Buffer.from([0xff, 0xd8, 0xff, 0xd9]);
  const checksum = createHash("sha256").update(bytes).digest("hex");
  const result = await new DisplayImages({
    compression: false,
    maxEdge: 800,
    quality: 80,
  }).get(randomUUID(), { bytes, checksum });
  assert.deepEqual(result.bytes, bytes);
  assert.equal(result.checksum, checksum);
  assert.equal(result.length, bytes.length);
});

test("conversion bounds dimensions and returns verifiable JPEG facts", async () => {
  const original = await sharp({
    create: { width: 1800, height: 900, channels: 3, background: "#aabbcc" },
  })
    .jpeg()
    .toBuffer();
  const checksum = createHash("sha256").update(original).digest("hex");
  const displays = new DisplayImages({
    compression: true,
    maxEdge: 800,
    quality: 70,
  });
  const id = randomUUID();
  const [first, second] = await Promise.all([
    displays.get(id, { bytes: original, checksum }),
    displays.get(id, { bytes: original, checksum }),
  ]);
  assert.deepEqual(first, second);
  assert.deepEqual(
    await sharp(first.bytes)
      .metadata()
      .then(({ width, height, format }) => ({ width, height, format })),
    { width: 800, height: 400, format: "jpeg" },
  );
  assert.equal(first.length, first.bytes.length);
  assert.equal(
    first.checksum,
    createHash("sha256").update(first.bytes).digest("hex"),
  );
  assert.equal(createHash("sha256").update(original).digest("hex"), checksum);
});

test("bad JPEG conversion falls back to the original", async () => {
  const bytes = Buffer.from([0xff, 0xd8, 0xff, 0xd9]);
  const checksum = createHash("sha256").update(bytes).digest("hex");
  const result = await new DisplayImages({
    compression: true,
    maxEdge: 800,
    quality: 80,
  }).get(randomUUID(), { bytes, checksum });
  assert.deepEqual(result.bytes, bytes);
  assert.equal(result.checksum, checksum);
});
