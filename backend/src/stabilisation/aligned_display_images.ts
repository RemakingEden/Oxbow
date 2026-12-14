import { createHash } from "node:crypto";
import sharp from "sharp";

export interface AlignedDisplayImage {
  bytes: Buffer;
  checksum: string;
}

export class AlignedDisplayImages {
  private readonly cache = new Map<string, AlignedDisplayImage>();
  private readonly pending = new Map<string, Promise<AlignedDisplayImage>>();
  private cacheBytes = 0;

  async get(png: Buffer, pngChecksum: string): Promise<AlignedDisplayImage> {
    const cached = this.cache.get(pngChecksum);
    if (cached) return cached;
    const running = this.pending.get(pngChecksum);
    if (running) return running;
    const task = this.convert(png).then((result) => {
      if (result.bytes.length > 8 * 1024 * 1024) return result;
      while (this.cacheBytes + result.bytes.length > 32 * 1024 * 1024) {
        const oldest = this.cache.keys().next().value;
        if (oldest === undefined) break;
        this.cacheBytes -= this.cache.get(oldest)!.bytes.length;
        this.cache.delete(oldest);
      }
      this.cache.set(pngChecksum, result);
      this.cacheBytes += result.bytes.length;
      return result;
    });
    this.pending.set(pngChecksum, task);
    try {
      return await task;
    } finally {
      this.pending.delete(pngChecksum);
    }
  }

  private async convert(png: Buffer): Promise<AlignedDisplayImage> {
    const bytes = await sharp(png, { limitInputPixels: 40_000_000 })
      .webp({ quality: 90, alphaQuality: 100, effort: 4 })
      .toBuffer();
    return {
      bytes,
      checksum: createHash("sha256").update(bytes).digest("hex"),
    };
  }
}
