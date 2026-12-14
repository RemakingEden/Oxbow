import { createHash } from "node:crypto";
import sharp from "sharp";
import type { Config } from "../config.js";
import { maxImageBytes } from "./contract_limits.js";

export interface DisplayImage {
  bytes: Buffer;
  checksum: string;
  length: number;
  mediaType: "image/jpeg";
}

function facts(bytes: Buffer): DisplayImage {
  return {
    bytes,
    checksum: createHash("sha256").update(bytes).digest("hex"),
    length: bytes.length,
    mediaType: "image/jpeg",
  };
}

export class DisplayImages {
  private readonly cache = new Map<string, DisplayImage>();
  private readonly pending = new Map<string, Promise<DisplayImage>>();
  private cacheBytes = 0;

  constructor(private readonly config: Config["displayImage"]) {}

  async get(
    observationId: string,
    original: { bytes: Buffer; checksum: string },
  ): Promise<DisplayImage> {
    const source = facts(original.bytes);
    if (source.checksum !== original.checksum)
      throw new Error("Original photograph checksum mismatch");
    if (!this.config.compression) return source;
    const key = `${observationId}:${original.checksum}:${this.config.maxEdge}:${this.config.quality}`;
    const cached = this.cache.get(key);
    if (cached) return cached;
    const running = this.pending.get(key);
    if (running) return running;
    const task = this.convert(original.bytes, source).then((result) => {
      if (result === source || result.length > 8 * 1024 * 1024) return result;
      while (this.cacheBytes + result.length > 32 * 1024 * 1024) {
        const oldest = this.cache.keys().next().value;
        if (oldest === undefined) break;
        this.cacheBytes -= this.cache.get(oldest)!.length;
        this.cache.delete(oldest);
      }
      this.cache.set(key, result);
      this.cacheBytes += result.length;
      return result;
    });
    this.pending.set(key, task);
    try {
      return await task;
    } finally {
      this.pending.delete(key);
    }
  }

  private async convert(
    bytes: Buffer,
    fallback: DisplayImage,
  ): Promise<DisplayImage> {
    try {
      const output = await sharp(bytes, { limitInputPixels: 40_000_000 })
        .rotate()
        .resize({
          width: this.config.maxEdge,
          height: this.config.maxEdge,
          fit: "inside",
          withoutEnlargement: true,
        })
        .jpeg({ quality: this.config.quality, mozjpeg: true })
        .toBuffer();
      if (output.length > maxImageBytes) return fallback;
      return facts(output);
    } catch {
      return fallback;
    }
  }
}
