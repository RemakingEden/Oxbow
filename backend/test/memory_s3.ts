import {
  DeleteObjectCommand,
  DeleteObjectsCommand,
  GetObjectCommand,
  ListObjectVersionsCommand,
  ListObjectsV2Command,
  PutObjectCommand,
  type S3Client,
} from "@aws-sdk/client-s3";

export class MemoryS3 {
  readonly objects = new Map<string, Buffer>();
  failNextPut = false;
  failNextGet = false;
  failNextDelete = false;

  asClient(): S3Client {
    return this as unknown as S3Client;
  }

  async send(command: unknown): Promise<unknown> {
    if (command instanceof PutObjectCommand) {
      const key = command.input.Key!;
      if (this.failNextPut) {
        this.failNextPut = false;
        throw new Error("S3 temporarily unavailable");
      }
      if (command.input.IfNoneMatch === "*" && this.objects.has(key)) {
        throw Object.assign(new Error("Object exists"), {
          name: "PreconditionFailed",
          $metadata: { httpStatusCode: 412 },
        });
      }
      this.objects.set(key, Buffer.from(command.input.Body as Buffer));
      return {};
    }
    if (command instanceof GetObjectCommand) {
      if (this.failNextGet) {
        this.failNextGet = false;
        throw new Error("S3 temporarily unavailable");
      }
      const bytes = this.objects.get(command.input.Key!);
      if (!bytes) {
        throw Object.assign(new Error("Object missing"), {
          name: "NoSuchKey",
          $metadata: { httpStatusCode: 404 },
        });
      }
      return { Body: { transformToByteArray: async () => bytes } };
    }
    if (command instanceof DeleteObjectCommand) {
      if (this.failNextDelete) {
        this.failNextDelete = false;
        throw new Error("S3 temporarily unavailable");
      }
      this.objects.delete(command.input.Key!);
      return {};
    }
    if (command instanceof ListObjectVersionsCommand) {
      return {
        Versions: [...this.objects.keys()]
          .filter((key) => key.startsWith(command.input.Prefix ?? ""))
          .map((Key) => ({ Key, VersionId: "null" })),
        DeleteMarkers: [],
        IsTruncated: false,
      };
    }
    if (command instanceof DeleteObjectsCommand) {
      if (this.failNextDelete) {
        this.failNextDelete = false;
        throw new Error("S3 temporarily unavailable");
      }
      for (const object of command.input.Delete?.Objects ?? [])
        if (object.Key) this.objects.delete(object.Key);
      return { Errors: [] };
    }
    if (command instanceof ListObjectsV2Command) {
      return {
        Contents: [...this.objects.keys()]
          .filter((key) => key.startsWith(command.input.Prefix ?? ""))
          .map((Key) => ({ Key })),
        IsTruncated: false,
      };
    }
    throw new Error("Unexpected S3 operation");
  }
}
