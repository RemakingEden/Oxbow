import { randomUUID } from "node:crypto";
import { constants } from "node:fs";
import { mkdir, open, link, unlink, readdir, chmod } from "node:fs/promises";
import { dirname, join, resolve } from "node:path";
import {
  StorageFailure,
  verifyBytes,
  validId,
  type ImageFacts,
} from "./manifest.js";
import type { StabilisationMethod } from "../config.js";
import {
  readDerivedImage,
  verifyGeneratedPng,
} from "../stabilisation/derived_files.js";

export class PhotoFiles {
  constructor(private readonly root: string) {}
  async initialize(): Promise<void> {
    await mkdir(join(this.root, "staging"), { recursive: true });
    await mkdir(join(this.root, "originals"), { recursive: true });
    await mkdir(join(this.root, "stabilised"), {
      recursive: true,
      mode: 0o770,
    });
    await chmod(join(this.root, "stabilised"), 0o770);
    let directory = resolve(this.root);
    while (true) {
      await this.syncDirectory(directory);
      const parent = dirname(directory);
      if (parent === directory) break;
      directory = parent;
    }
  }
  async prepareWorkerAccess(): Promise<void> {
    await this.initialize();
    await chmod(join(this.root, "originals"), 0o750);
    for (const name of await readdir(join(this.root, "originals"))) {
      if (!name.endsWith(".jpg") || !validId(name.slice(0, -4))) continue;
      await this.makeWorkerReadable(join(this.root, "originals", name));
    }
  }
  private async makeWorkerReadable(path: string): Promise<void> {
    const file = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW);
    try {
      if (!(await file.stat()).isFile())
        throw new StorageFailure(503, "Photograph storage requires attention");
      await file.chmod(0o640);
    } finally {
      await file.close();
    }
  }
  protected async syncDirectory(path: string): Promise<void> {
    const directory = await open(path, "r");
    try {
      await directory.sync();
    } finally {
      await directory.close();
    }
  }
  private stagedPath(name: string): string {
    if (!name.endsWith(".part") || !validId(name.slice(0, -5)))
      throw new StorageFailure(503, "Photograph storage requires attention");
    return join(this.root, "staging", name);
  }
  originalPath(id: string): string {
    if (!validId(id))
      throw new StorageFailure(400, "Invalid observation identifier");
    return join(this.root, "originals", id + ".jpg");
  }
  async stage(bytes: Buffer): Promise<string> {
    await this.initialize();
    const name = randomUUID() + ".part";
    const file = await open(this.stagedPath(name), "wx", 0o600);
    try {
      await file.writeFile(bytes);
      await file.sync();
    } finally {
      await file.close();
    }
    await this.syncDirectory(join(this.root, "staging"));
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
    const name = `${reviewId}.part`;
    const temporary = await this.stage(bytes);
    try {
      try {
        await link(this.stagedPath(temporary), this.stagedPath(name));
      } catch (error) {
        if ((error as NodeJS.ErrnoException).code !== "EEXIST") throw error;
      }
      await this.verified(this.stagedPath(name), image);
      await this.syncDirectory(join(this.root, "staging"));
      return name;
    } finally {
      await this.removeStage(temporary);
    }
  }

  async removeStage(name: string): Promise<void> {
    try {
      await unlink(this.stagedPath(name));
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== "ENOENT") throw error;
    }
  }

  async linkReviewResult(
    reviewId: string,
    spotId: string,
    observationId: string,
    method: StabilisationMethod,
    algorithmVersion: number,
    reviewPath: string,
    checksum: string,
    length: number,
  ): Promise<string> {
    if (
      ![reviewId, spotId, observationId].every(validId) ||
      !["sift_similarity", "ecc_rigid", "sift_perspective"].includes(method) ||
      !Number.isSafeInteger(algorithmVersion) ||
      algorithmVersion < 1
    ) {
      throw new StorageFailure(400, "Invalid review result identifier");
    }
    const verified = await verifyGeneratedPng(reviewPath);
    if (verified.checksum !== checksum || verified.length !== length)
      throw new StorageFailure(503, "Review result storage requires attention");
    const relative = `stabilised/${spotId}/${observationId}/${method}/${algorithmVersion}/1/${reviewId}.png`;
    const target = join(this.root, relative);
    let directory = this.root;
    for (const segment of [
      "stabilised",
      spotId,
      observationId,
      method,
      String(algorithmVersion),
      "1",
    ]) {
      directory = join(directory, segment);
      await mkdir(directory, { recursive: true, mode: 0o770 });
      await chmod(directory, 0o770);
    }
    try {
      await link(reviewPath, target);
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== "EEXIST") throw error;
    }
    await readDerivedImage(this.root, relative, checksum, length);
    await this.syncDirectory(dirname(target));
    return relative;
  }
  private async verified(path: string, image: ImageFacts): Promise<Buffer> {
    const file = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW);
    try {
      const stat = await file.stat();
      if (!stat.isFile() || stat.size !== image.length)
        throw new StorageFailure(503, "Photograph storage requires attention");
      const bytes = await file.readFile();
      try {
        verifyBytes(bytes, image);
      } catch {
        throw new StorageFailure(503, "Photograph storage requires attention");
      }
      return bytes;
    } finally {
      await file.close();
    }
  }
  async original(id: string, image: ImageFacts): Promise<Buffer> {
    return this.verified(this.originalPath(id), image);
  }
  async removeOriginal(id: string): Promise<void> {
    try {
      await unlink(this.originalPath(id));
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== "ENOENT") throw error;
    }
    await this.syncDirectory(join(this.root, "originals"));
  }
  async publish(staged: string, id: string, image: ImageFacts): Promise<void> {
    const target = this.originalPath(id);
    try {
      await this.original(id, image);
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== "ENOENT") throw error;
      await this.verified(this.stagedPath(staged), image);
      try {
        await link(this.stagedPath(staged), target);
      } catch (error) {
        if ((error as NodeJS.ErrnoException).code !== "EEXIST") throw error;
      }
      await this.original(id, image);
    }
    const file = await open(target, "r");
    try {
      await file.chmod(0o640);
      await file.sync();
    } finally {
      await file.close();
    }
    await this.syncDirectory(join(this.root, "originals"));
    try {
      await unlink(this.stagedPath(staged));
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== "ENOENT") throw error;
    }
    await this.syncDirectory(join(this.root, "staging"));
  }
}
