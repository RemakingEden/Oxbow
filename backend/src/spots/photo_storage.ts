import type { ImageFacts } from "./manifest.js";

export interface PhotoStorage {
  initialize(): Promise<void>;
  stage(bytes: Buffer): Promise<string>;
  stageFromReview(
    reviewId: string,
    bytes: Buffer,
    image: ImageFacts,
  ): Promise<string>;
  removeStage(name: string): Promise<void>;
  original(id: string, image: ImageFacts): Promise<Buffer>;
  publish(staged: string, id: string, image: ImageFacts): Promise<void>;
  removeOriginal(id: string): Promise<void>;
}
