import { createHash } from "node:crypto";
import {
  GetObjectCommand,
  ListObjectVersionsCommand,
  PutObjectCommand,
  type S3Client,
} from "@aws-sdk/client-s3";
import { maxDerivedImageBytes } from "./derived_image_limits.js";
import { deleteS3KeyVersions } from "../storage/s3_delete_versions.js";
import { validId } from "../spots/manifest.js";
import {
  verifyDerivedBytes,
  verifyDerivedRecord,
  type DerivedStorage,
} from "./derived_storage.js";

function httpStatus(error: unknown): number | undefined {
  if (!error || typeof error !== "object" || !("$metadata" in error)) return;
  const metadata = error.$metadata;
  if (
    !metadata ||
    typeof metadata !== "object" ||
    !("httpStatusCode" in metadata)
  )
    return;
  return typeof metadata.httpStatusCode === "number"
    ? metadata.httpStatusCode
    : undefined;
}

export class S3DerivedStorage implements DerivedStorage {
  constructor(
    private readonly client: S3Client,
    private readonly bucket: string,
  ) {}

  async put(
    relativePath: string,
    bytes: Buffer,
    checksum: string,
  ): Promise<void> {
    verifyDerivedBytes(relativePath, bytes, checksum);
    try {
      await this.client.send(
        new PutObjectCommand({
          Bucket: this.bucket,
          Key: relativePath,
          Body: bytes,
          ContentType: "image/png",
          ContentLength: bytes.length,
          ChecksumSHA256: createHash("sha256").update(bytes).digest("base64"),
          IfNoneMatch: "*",
        }),
      );
    } catch (error) {
      if (httpStatus(error) !== 412) throw error;
      await this.get(relativePath, checksum, bytes.length);
    }
  }

  async get(
    relativePath: string,
    checksum: string,
    length: number,
  ): Promise<Buffer> {
    verifyDerivedRecord(relativePath, checksum, length);
    let response;
    try {
      response = await this.client.send(
        new GetObjectCommand({
          Bucket: this.bucket,
          Key: relativePath,
        }),
      );
    } catch (error) {
      if (httpStatus(error) === 404) throw new Error("Derived image missing");
      throw error;
    }
    if (!response.Body || (response.ContentLength ?? 0) > maxDerivedImageBytes)
      throw new Error("Invalid derived image response");
    const bytes = Buffer.from(await response.Body.transformToByteArray());
    verifyDerivedBytes(relativePath, bytes, checksum, length);
    return bytes;
  }

  async remove(relativePath: string): Promise<void> {
    verifyDerivedRecord(relativePath, "0".repeat(64), 33);
    await deleteS3KeyVersions(this.client, this.bucket, relativePath);
  }

  async removeSpot(spotId: string): Promise<void> {
    if (!validId(spotId)) throw new Error("Invalid spot identifier");
    await this.removePrefix(`stabilised/${spotId}/`);
  }

  async removeObservation(
    spotId: string,
    observationId: string,
  ): Promise<void> {
    if (!validId(spotId) || !validId(observationId))
      throw new Error("Invalid observation identifier");
    await this.removePrefix(`stabilised/${spotId}/${observationId}/`);
  }

  private async removePrefix(prefix: string): Promise<void> {
    for (;;) {
      const page = await this.client.send(
        new ListObjectVersionsCommand({
          Bucket: this.bucket,
          Prefix: prefix,
          MaxKeys: 1000,
        }),
      );
      const keys = new Set(
        [...(page.Versions ?? []), ...(page.DeleteMarkers ?? [])]
          .map((entry) => entry.Key)
          .filter((key): key is string => !!key && key.startsWith(prefix)),
      );
      if (keys.size === 0) return;
      for (const key of keys)
        await deleteS3KeyVersions(this.client, this.bucket, key);
    }
  }
}
