import sharp from "sharp";
import type { Config } from "../config.js";
import { StorageFailure } from "./manifest.js";

export async function enforceUploadImage(
  bytes: Buffer,
  config: Config,
): Promise<void> {
  if (config.uploadImage === null) return;
  if (
    config.uploadImageMaxBytes !== null &&
    bytes.length > config.uploadImageMaxBytes
  )
    throw new StorageFailure(
      413,
      "Photograph exceeds this project's upload size limit",
    );
  let metadata;
  try {
    metadata = await sharp(bytes, { limitInputPixels: 20_000_000 }).metadata();
  } catch {
    throw new StorageFailure(422, "Invalid JPEG photograph");
  }
  if (
    metadata.format !== "jpeg" ||
    !metadata.width ||
    !metadata.height ||
    Math.max(metadata.width, metadata.height) > config.uploadImage.maxEdge
  )
    throw new StorageFailure(
      413,
      "Photograph exceeds this project's upload dimensions",
    );
}
