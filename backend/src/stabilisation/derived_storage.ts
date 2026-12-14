import { createHash, randomUUID } from "node:crypto";
import { constants } from "node:fs";
import { link, mkdir, open, unlink, rm, lstat } from "node:fs/promises";
import { dirname, join, resolve, sep } from "node:path";
import { validId } from "../spots/manifest.js";
import { readDerivedImage } from "./derived_files.js";
import {
  hasValidDerivedImageHeader,
  maxDerivedImageBytes,
} from "./derived_image_limits.js";

const derivedPathPattern =
  /^stabilised\/[a-f0-9-]+\/[a-f0-9-]+\/(sift_similarity|ecc_rigid|sift_perspective)\/[1-9]\d*\/[1-9]\d*\/[a-f0-9-]+\.png$/;

export function verifyDerivedRecord(
  relativePath: string,
  checksum: string,
  length: number,
): void {
  if (
    !derivedPathPattern.test(relativePath) ||
    !/^[a-f0-9]{64}$/.test(checksum) ||
    !Number.isSafeInteger(length) ||
    length < 33 ||
    length > maxDerivedImageBytes
  )
    throw new Error("Invalid derived image record");
}

export function verifyDerivedBytes(
  relativePath: string,
  bytes: Buffer,
  checksum: string,
  length = bytes.length,
): void {
  verifyDerivedRecord(relativePath, checksum, length);
  if (
    bytes.length !== length ||
    !hasValidDerivedImageHeader(bytes) ||
    createHash("sha256").update(bytes).digest("hex") !== checksum
  ) {
    throw new Error("Derived image verification failed");
  }
}

export interface DerivedStorage {
  put(relativePath: string, bytes: Buffer, checksum: string): Promise<void>;
  get(relativePath: string, checksum: string, length: number): Promise<Buffer>;
  remove(relativePath: string): Promise<void>;
  removeSpot(spotId: string): Promise<void>;
  removeObservation(spotId: string, observationId: string): Promise<void>;
}

export class FilesystemDerivedStorage implements DerivedStorage {
  constructor(private readonly root: string) {}

  private absolute(relativePath: string): string {
    if (!derivedPathPattern.test(relativePath))
      throw new Error("Invalid derived image path");
    const root = resolve(this.root);
    const absolutePath = resolve(join(root, relativePath));
    if (!absolutePath.startsWith(root + sep))
      throw new Error("Invalid derived image path");
    return absolutePath;
  }

  async put(
    relativePath: string,
    bytes: Buffer,
    checksum: string,
  ): Promise<void> {
    verifyDerivedBytes(relativePath, bytes, checksum);
    const finalPath = this.absolute(relativePath);
    const directory = dirname(finalPath);
    await mkdir(directory, { recursive: true });
    const temporaryPath = `${finalPath}.${randomUUID()}.part`;
    const file = await open(temporaryPath, "wx", 0o640);
    try {
      await file.writeFile(bytes);
      await file.sync();
    } finally {
      await file.close();
    }
    try {
      try {
        await link(temporaryPath, finalPath);
      } catch (error) {
        if ((error as NodeJS.ErrnoException).code !== "EEXIST") throw error;
        await this.get(relativePath, checksum, bytes.length);
      }
      const folder = await open(
        directory,
        constants.O_RDONLY | constants.O_NOFOLLOW,
      );
      try {
        await folder.sync();
      } finally {
        await folder.close();
      }
    } finally {
      await unlink(temporaryPath);
    }
  }

  async get(
    relativePath: string,
    checksum: string,
    length: number,
  ): Promise<Buffer> {
    return readDerivedImage(this.root, relativePath, checksum, length);
  }

  async remove(relativePath: string): Promise<void> {
    try {
      await unlink(this.absolute(relativePath));
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== "ENOENT") throw error;
    }
  }

  async removeSpot(spotId: string): Promise<void> {
    if (!validId(spotId)) throw new Error("Invalid spot identifier");
    const directory = resolve(join(this.root, "stabilised", spotId));
    const root = resolve(join(this.root, "stabilised"));
    if (!directory.startsWith(root + sep)) throw new Error("Invalid spot path");
    try {
      const stat = await lstat(directory);
      if (!stat.isDirectory() || stat.isSymbolicLink())
        throw new Error("Unsafe spot image directory");
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code === "ENOENT") return;
      throw error;
    }
    await rm(directory, { recursive: true, force: true });
  }

  async removeObservation(
    spotId: string,
    observationId: string,
  ): Promise<void> {
    if (!validId(spotId) || !validId(observationId))
      throw new Error("Invalid observation identifier");
    const directory = resolve(
      join(this.root, "stabilised", spotId, observationId),
    );
    const root = resolve(join(this.root, "stabilised", spotId));
    if (!directory.startsWith(root + sep))
      throw new Error("Invalid observation path");
    try {
      const stat = await lstat(directory);
      if (!stat.isDirectory() || stat.isSymbolicLink())
        throw new Error("Unsafe observation image directory");
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code === "ENOENT") return;
      throw error;
    }
    await rm(directory, { recursive: true, force: true });
  }
}
