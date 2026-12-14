import { createHash } from "node:crypto";
import { constants } from "node:fs";
import { open } from "node:fs/promises";
import { join, resolve, sep } from "node:path";
import {
  hasValidDerivedImageHeader,
  maxDerivedImageBytes,
} from "./derived_image_limits.js";

export async function verifyGeneratedPng(path: string): Promise<{
  checksum: string;
  length: number;
}> {
  const file = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW);
  try {
    const stat = await file.stat();
    if (!stat.isFile() || stat.size < 33 || stat.size > maxDerivedImageBytes)
      throw new Error("Derived PNG has an invalid size");
    const bytes = await file.readFile();
    if (!hasValidDerivedImageHeader(bytes))
      throw new Error("Derived PNG has an invalid header");
    await file.sync();
    return {
      checksum: createHash("sha256").update(bytes).digest("hex"),
      length: bytes.length,
    };
  } finally {
    await file.close();
  }
}

export async function readDerivedImage(
  photoDirectory: string,
  relativePath: string,
  expectedChecksum: string,
  expectedLength: number,
): Promise<Buffer> {
  const root = resolve(photoDirectory);
  const path = resolve(join(root, relativePath));
  if (
    !/^stabilised\/[a-f0-9-]+\/[a-f0-9-]+\/(sift_similarity|ecc_rigid|sift_perspective)\/[1-9]\d*\/[1-9]\d*\/[a-f0-9-]+\.png$/.test(
      relativePath,
    ) ||
    !path.startsWith(root + sep) ||
    !/^[a-f0-9]{64}$/.test(expectedChecksum) ||
    !Number.isSafeInteger(expectedLength) ||
    expectedLength < 33 ||
    expectedLength > maxDerivedImageBytes
  ) {
    throw new Error("Invalid derived image record");
  }
  const file = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW);
  try {
    const details = await file.stat();
    if (!details.isFile() || details.size !== expectedLength)
      throw new Error("Derived image length mismatch");
    const bytes = await file.readFile();
    if (
      !hasValidDerivedImageHeader(bytes) ||
      createHash("sha256").update(bytes).digest("hex") !== expectedChecksum
    ) {
      throw new Error("Derived image verification failed");
    }
    return bytes;
  } finally {
    await file.close();
  }
}
