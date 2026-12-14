import { createHash } from "node:crypto";
import {
  DeleteObjectCommand,
  GetObjectCommand,
  ListObjectVersionsCommand,
  PutObjectCommand,
  type S3Client,
} from "@aws-sdk/client-s3";
import { maxImageBytes } from "../spots/contract_limits.js";
import {
  StorageFailure,
  validId,
  verifyBytes,
  type ImageFacts,
} from "../spots/manifest.js";
import type { ReviewStorage } from "./review_storage.js";
import { deleteS3KeyVersions } from "../storage/s3_delete_versions.js";
import type { StabilisationMethod } from "../config.js";
import {
  hasValidDerivedImageHeader,
  maxDerivedImageBytes,
} from "../stabilisation/derived_image_limits.js";

function status(error: unknown): number | undefined {
  if (!error || typeof error !== "object" || !("$metadata" in error))
    return undefined;
  const metadata = error.$metadata;
  if (
    !metadata ||
    typeof metadata !== "object" ||
    !("httpStatusCode" in metadata)
  )
    return undefined;
  return typeof metadata.httpStatusCode === "number"
    ? metadata.httpStatusCode
    : undefined;
}

function unavailable(): StorageFailure {
  return new StorageFailure(
    503,
    "Review photograph storage requires attention",
  );
}

export class S3ReviewStorage implements ReviewStorage {
  private readonly prefix: string;

  constructor(
    private readonly client: S3Client,
    private readonly bucket: string,
    keyPrefix = "",
  ) {
    if (keyPrefix && !/^(?:[a-z0-9][a-z0-9_-]*\/)+$/.test(keyPrefix)) {
      throw new Error("Invalid S3 review key prefix");
    }
    this.prefix = keyPrefix;
  }

  async initialize(): Promise<void> {}

  private key(id: string): string {
    if (!validId(id))
      throw new StorageFailure(400, "Invalid review identifier");
    return `${this.prefix}reviews/${id}/photo.jpg`;
  }

  private resultKey(
    id: string,
    method: StabilisationMethod,
    token: string,
  ): string {
    if (
      !validId(id) ||
      !validId(token) ||
      !["sift_similarity", "ecc_rigid", "sift_perspective"].includes(method)
    )
      throw new StorageFailure(400, "Invalid review result identifier");
    return `${this.prefix}reviews/${id}/${method}/${token}.png`;
  }

  private validResultKey(key: string): boolean {
    return (
      /^reviews\/[a-f0-9-]{36}\/(sift_similarity|ecc_rigid|sift_perspective)\/[a-f0-9-]{36}\.png$/.test(
        key.slice(this.prefix.length),
      ) && key.startsWith(this.prefix)
    );
  }

  async putResult(
    id: string,
    method: StabilisationMethod,
    token: string,
    bytes: Buffer,
    checksum: string,
  ): Promise<string> {
    const key = this.resultKey(id, method, token);
    if (
      !hasValidDerivedImageHeader(bytes) ||
      bytes.length > maxDerivedImageBytes ||
      createHash("sha256").update(bytes).digest("hex") !== checksum
    )
      throw unavailable();
    try {
      await this.client.send(
        new PutObjectCommand({
          Bucket: this.bucket,
          Key: key,
          Body: bytes,
          ContentType: "image/png",
          ContentLength: bytes.length,
          ChecksumSHA256: createHash("sha256").update(bytes).digest("base64"),
          IfNoneMatch: "*",
        }),
      );
    } catch (error) {
      if (status(error) !== 412) throw error;
      await this.verifiedResult(key, checksum, bytes.length);
    }
    return key;
  }

  async verifiedResult(
    key: string,
    checksum: string,
    length: number,
  ): Promise<Buffer> {
    if (
      !this.validResultKey(key) ||
      !/^[a-f0-9]{64}$/.test(checksum) ||
      !Number.isSafeInteger(length) ||
      length < 33 ||
      length > maxDerivedImageBytes
    )
      throw unavailable();
    let response;
    try {
      response = await this.client.send(
        new GetObjectCommand({ Bucket: this.bucket, Key: key }),
      );
    } catch (error) {
      if (status(error) === 404) throw unavailable();
      throw error;
    }
    if (!response.Body || (response.ContentLength ?? 0) > maxDerivedImageBytes)
      throw unavailable();
    const bytes = Buffer.from(await response.Body.transformToByteArray());
    if (
      bytes.length !== length ||
      !hasValidDerivedImageHeader(bytes) ||
      createHash("sha256").update(bytes).digest("hex") !== checksum
    )
      throw unavailable();
    return bytes;
  }

  async removeResult(key: string): Promise<void> {
    if (!this.validResultKey(key)) throw unavailable();
    await this.client.send(
      new DeleteObjectCommand({ Bucket: this.bucket, Key: key }),
    );
  }

  async put(id: string, bytes: Buffer, image: ImageFacts): Promise<void> {
    verifyBytes(bytes, image);
    try {
      await this.client.send(
        new PutObjectCommand({
          Bucket: this.bucket,
          Key: this.key(id),
          Body: bytes,
          ContentType: "image/jpeg",
          ContentLength: bytes.length,
          ChecksumSHA256: createHash("sha256").update(bytes).digest("base64"),
          IfNoneMatch: "*",
        }),
      );
    } catch (error) {
      if (status(error) !== 412) throw error;
    }
    await this.verified(id, image);
  }

  async verified(id: string, image: ImageFacts): Promise<Buffer> {
    let bytes: Buffer;
    try {
      const response = await this.client.send(
        new GetObjectCommand({ Bucket: this.bucket, Key: this.key(id) }),
      );
      if (!response.Body || (response.ContentLength ?? 0) > maxImageBytes)
        throw unavailable();
      bytes = Buffer.from(await response.Body.transformToByteArray());
    } catch (error) {
      if (status(error) === 404) throw unavailable();
      throw error;
    }
    if (bytes.length > maxImageBytes) throw unavailable();
    try {
      verifyBytes(bytes, image);
    } catch {
      throw unavailable();
    }
    return bytes;
  }

  async remove(id: string): Promise<void> {
    const prefix = `${this.prefix}reviews/${id}/`;
    this.key(id);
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
          .filter(
            (key): key is string =>
              !!key && (key === this.key(id) || this.validResultKey(key)),
          ),
      );
      if (keys.size === 0) return;
      for (const key of keys)
        await deleteS3KeyVersions(this.client, this.bucket, key);
    }
  }
}
