import { createHash, randomUUID } from "node:crypto";
import {
  GetObjectCommand,
  PutObjectCommand,
  type S3Client,
} from "@aws-sdk/client-s3";
import { maxImageBytes } from "./contract_limits.js";
import {
  StorageFailure,
  validId,
  verifyBytes,
  type ImageFacts,
} from "./manifest.js";
import type { PhotoStorage } from "./photo_storage.js";
import { deleteS3KeyVersions } from "../storage/s3_delete_versions.js";

function httpStatus(error: unknown): number | undefined {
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

function storageFailure(): StorageFailure {
  return new StorageFailure(503, "Photograph storage requires attention");
}

export class S3PhotoStorage implements PhotoStorage {
  private readonly prefix: string;

  constructor(
    private readonly client: S3Client,
    private readonly bucket: string,
    keyPrefix = "",
  ) {
    if (keyPrefix && !/^(?:[a-z0-9][a-z0-9_-]*\/)+$/.test(keyPrefix)) {
      throw new Error("Invalid S3 photo key prefix");
    }
    this.prefix = keyPrefix;
  }

  async initialize(): Promise<void> {}

  private stageKey(name: string): string {
    if (!validId(name)) throw storageFailure();
    return `${this.prefix}staging/${name}`;
  }

  private originalKey(id: string): string {
    if (!validId(id))
      throw new StorageFailure(400, "Invalid observation identifier");
    return `${this.prefix}originals/${id}.jpg`;
  }

  private async put(key: string, bytes: Buffer): Promise<void> {
    await this.client.send(
      new PutObjectCommand({
        Bucket: this.bucket,
        Key: key,
        Body: bytes,
        ContentType: "image/jpeg",
        ContentLength: bytes.length,
        ChecksumSHA256: createHash("sha256").update(bytes).digest("base64"),
        IfNoneMatch: "*",
      }),
    );
  }

  private async get(key: string): Promise<Buffer | undefined> {
    try {
      const response = await this.client.send(
        new GetObjectCommand({ Bucket: this.bucket, Key: key }),
      );
      if (!response.Body || (response.ContentLength ?? 0) > maxImageBytes)
        throw storageFailure();
      const bytes = Buffer.from(await response.Body.transformToByteArray());
      if (bytes.length > maxImageBytes) throw storageFailure();
      return bytes;
    } catch (error) {
      if (httpStatus(error) === 404) return undefined;
      throw error;
    }
  }

  async stage(bytes: Buffer): Promise<string> {
    if (bytes.length > maxImageBytes) throw storageFailure();
    const name = randomUUID();
    await this.put(this.stageKey(name), bytes);
    return name;
  }

  async stageFromReview(
    reviewId: string,
    bytes: Buffer,
    image: ImageFacts,
  ): Promise<string> {
    if (!validId(reviewId))
      throw new StorageFailure(400, "Invalid review identifier");
    verifyBytes(bytes, image);
    const key = this.stageKey(reviewId);
    try {
      await this.put(key, bytes);
    } catch (error) {
      if (httpStatus(error) !== 412) throw error;
    }
    const staged = await this.get(key);
    if (!staged) throw storageFailure();
    this.verifyStored(staged, image);
    return reviewId;
  }

  async removeStage(name: string): Promise<void> {
    await deleteS3KeyVersions(this.client, this.bucket, this.stageKey(name));
  }
  async removeOriginal(id: string): Promise<void> {
    await deleteS3KeyVersions(this.client, this.bucket, this.originalKey(id));
  }

  private verifyStored(bytes: Buffer, image: ImageFacts): void {
    try {
      verifyBytes(bytes, image);
    } catch {
      throw storageFailure();
    }
  }

  async original(id: string, image: ImageFacts): Promise<Buffer> {
    const bytes = await this.get(this.originalKey(id));
    if (!bytes) throw storageFailure();
    this.verifyStored(bytes, image);
    return bytes;
  }

  async publish(staged: string, id: string, image: ImageFacts): Promise<void> {
    const key = this.originalKey(id);
    const existing = await this.get(key);
    if (existing) {
      this.verifyStored(existing, image);
      await this.removeStage(staged);
      return;
    }
    const bytes = await this.get(this.stageKey(staged));
    if (!bytes) throw storageFailure();
    this.verifyStored(bytes, image);
    try {
      await this.put(key, bytes);
    } catch (error) {
      if (httpStatus(error) !== 412) throw error;
    }
    await this.original(id, image);
    await this.removeStage(staged);
  }
}
