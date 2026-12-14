import type { ImageFacts } from "../spots/manifest.js";

export interface ReviewStorage {
  initialize(): Promise<void>;
  put(id: string, bytes: Buffer, image: ImageFacts): Promise<void>;
  verified(id: string, image: ImageFacts): Promise<Buffer>;
  remove(id: string): Promise<void>;
}
