import {
  DetectModerationLabelsCommand,
  RekognitionClient,
} from "@aws-sdk/client-rekognition";
import sharp from "sharp";

export class PhotoFlagged extends Error {
  constructor() {
    super(
      "This photo was flagged as potentially explicit. Please take and upload another photo.",
    );
  }
}

export interface PhotoModeration {
  check(bytes: Buffer): Promise<void>;
}

export class RekognitionPhotoModeration implements PhotoModeration {
  private readonly client: RekognitionClient;

  constructor(region: string) {
    this.client = new RekognitionClient({ region });
  }

  async check(bytes: Buffer): Promise<void> {
    // Send a bounded derivative to Rekognition. The captured original stays unchanged.
    const preview = await sharp(bytes)
      .rotate()
      .resize({
        width: 1024,
        height: 1024,
        fit: "inside",
        withoutEnlargement: true,
      })
      .jpeg({ quality: 80 })
      .toBuffer();
    const result = await this.client.send(
      new DetectModerationLabelsCommand({
        Image: { Bytes: preview },
        MinConfidence: 90,
      }),
      { abortSignal: AbortSignal.timeout(15_000) },
    );
    if (
      result.ModerationLabels?.some(
        (label) =>
          label.ParentName === "Explicit Nudity" ||
          label.Name === "Explicit Nudity",
      )
    ) {
      throw new PhotoFlagged();
    }
  }
}
