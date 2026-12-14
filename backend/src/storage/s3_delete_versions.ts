import {
  DeleteObjectsCommand,
  ListObjectVersionsCommand,
  type S3Client,
} from "@aws-sdk/client-s3";

/** Remove every version and delete marker for one exact key in a versioned bucket. */
export async function deleteS3KeyVersions(
  client: S3Client,
  bucket: string,
  key: string,
): Promise<void> {
  for (;;) {
    const listed = await client.send(
      new ListObjectVersionsCommand({
        Bucket: bucket,
        Prefix: key,
        MaxKeys: 1000,
      }),
    );
    const objects = [
      ...(listed.Versions ?? []),
      ...(listed.DeleteMarkers ?? []),
    ]
      .filter((version) => version.Key === key && version.VersionId)
      .map((version) => ({ Key: key, VersionId: version.VersionId! }));
    if (objects.length === 0) return;
    const deleted = await client.send(
      new DeleteObjectsCommand({
        Bucket: bucket,
        Delete: { Objects: objects, Quiet: true },
      }),
    );
    if (deleted.Errors?.length)
      throw new Error("S3 object version deletion failed");
  }
}
