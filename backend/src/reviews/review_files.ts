import { randomUUID } from "node:crypto";
import { constants } from "node:fs";
import { chmod, mkdir, open, rename, unlink } from "node:fs/promises";
import { join, dirname } from "node:path";
import {
  StorageFailure,
  validId,
  verifyBytes,
  type ImageFacts,
} from "../spots/manifest.js";
import type { StabilisationMethod } from "../config.js";

const reviewMethods: readonly StabilisationMethod[] = [
  "sift_similarity",
  "ecc_rigid",
  "sift_perspective",
];

export class ReviewFiles {
  constructor(private readonly root: string) {}

  directoryPath(): string {
    return join(this.root, "staging", "reviews");
  }

  path(id: string): string {
    if (!validId(id))
      throw new StorageFailure(400, "Invalid review identifier");
    return join(this.directoryPath(), `${id}.jpg`);
  }

  resultPath(id: string, method: StabilisationMethod): string {
    if (!validId(id) || !reviewMethods.includes(method))
      throw new StorageFailure(400, "Invalid review result identifier");
    return join(this.directoryPath(), `${id}.${method}.png`);
  }

  async initialize(): Promise<void> {
    await mkdir(this.directoryPath(), { recursive: true, mode: 0o770 });
    await chmod(this.directoryPath(), 0o770);
  }

  async sync(): Promise<void> {
    const directory = await open(this.directoryPath(), "r");
    try {
      await directory.sync();
    } finally {
      await directory.close();
    }
  }

  async put(id: string, bytes: Buffer, image: ImageFacts): Promise<void> {
    verifyBytes(bytes, image);
    await this.initialize();
    const temporary = join(this.directoryPath(), `${randomUUID()}.part`);
    const file = await open(temporary, "wx", 0o640);
    try {
      await file.writeFile(bytes);
      await file.sync();
    } finally {
      await file.close();
    }
    try {
      await rename(temporary, this.path(id));
      await this.sync();
    } finally {
      await this.removePath(temporary);
    }
  }

  async verified(id: string, image: ImageFacts): Promise<Buffer> {
    const file = await open(
      this.path(id),
      constants.O_RDONLY | constants.O_NOFOLLOW,
    );
    try {
      const stat = await file.stat();
      if (!stat.isFile() || stat.size !== image.length)
        throw new StorageFailure(
          503,
          "Review photograph storage requires attention",
        );
      const bytes = await file.readFile();
      verifyBytes(bytes, image);
      return bytes;
    } finally {
      await file.close();
    }
  }

  private async removePath(path: string): Promise<void> {
    try {
      await unlink(path);
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== "ENOENT") throw error;
    }
  }

  async remove(id: string): Promise<void> {
    await this.removePath(this.path(id));
    await this.removePath(join(dirname(this.directoryPath()), `${id}.part`));
    for (const method of reviewMethods)
      await this.removePath(this.resultPath(id, method));
  }
}
