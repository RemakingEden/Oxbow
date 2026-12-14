import assert from "node:assert/strict";
import { test } from "node:test";
import {
  DeleteObjectsCommand,
  ListObjectVersionsCommand,
  type S3Client,
} from "@aws-sdk/client-s3";
import { deleteS3KeyVersions } from "./s3_delete_versions.js";

test("permanent S3 cleanup removes every version and delete marker of one exact key", async () => {
  const key = "originals/11111111-1111-4111-8111-111111111111.jpg";
  const versions = new Map([
    [key, ["v1", "v2", "delete-marker"]],
    [key + "-other", ["keep"]],
  ]);
  const client = {
    send: async (command: unknown) => {
      if (command instanceof ListObjectVersionsCommand) {
        const list = versions.get(key) ?? [];
        return {
          Versions: list
            .filter((v) => v !== "delete-marker")
            .map((VersionId) => ({ Key: key, VersionId })),
          DeleteMarkers: list.includes("delete-marker")
            ? [{ Key: key, VersionId: "delete-marker" }]
            : [],
        };
      }
      if (command instanceof DeleteObjectsCommand) {
        const deleted = new Set(
          command.input.Delete?.Objects?.map((object) => object.VersionId),
        );
        versions.set(
          key,
          (versions.get(key) ?? []).filter((id) => !deleted.has(id)),
        );
        return { Errors: [] };
      }
      throw new Error("Unexpected S3 operation");
    },
  } as unknown as S3Client;
  await deleteS3KeyVersions(client, "bucket", key);
  assert.deepEqual(versions.get(key), []);
  assert.deepEqual(versions.get(key + "-other"), ["keep"]);
});
