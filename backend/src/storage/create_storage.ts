import type { Config } from "../config.js";
import { PhotoFiles } from "../spots/photo_files.js";
import { ReviewFiles } from "../reviews/review_files.js";
import { S3Client } from "@aws-sdk/client-s3";
import type { PhotoStorage } from "../spots/photo_storage.js";
import type { ReviewStorage } from "../reviews/review_storage.js";
import { S3PhotoStorage } from "../spots/s3_photo_storage.js";
import { S3ReviewStorage } from "../reviews/s3_review_storage.js";
import {
  FilesystemDerivedStorage,
  type DerivedStorage,
} from "../stabilisation/derived_storage.js";
import { S3DerivedStorage } from "../stabilisation/s3_derived_storage.js";

export function createStorage(config: Config): {
  photos: PhotoStorage;
  reviews: ReviewStorage;
  derived: DerivedStorage;
} {
  if (config.photoStorage.kind === "s3") {
    const { bucket, region } = config.photoStorage;
    const client = new S3Client({ region });
    return {
      photos: new S3PhotoStorage(client, bucket),
      reviews: new S3ReviewStorage(client, bucket),
      derived: new S3DerivedStorage(client, bucket),
    };
  }
  const directory = config.photoStorage.directory;
  return {
    photos: new PhotoFiles(directory),
    reviews: new ReviewFiles(directory),
    derived: new FilesystemDerivedStorage(directory),
  };
}
