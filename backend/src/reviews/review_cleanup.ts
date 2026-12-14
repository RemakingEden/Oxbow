import { lstat, readdir, unlink } from "node:fs/promises";
import { join } from "node:path";
import type { Pool } from "pg";
import { ReviewFiles } from "./review_files.js";
import type { ReviewStorage } from "./review_storage.js";
import { validId } from "../spots/manifest.js";
import { UploadQuota } from "../limits/upload_quota.js";

const expiryMilliseconds = 24 * 60 * 60 * 1000;
const maxRowsPerSweep = 100;
const maxOrphansPerSweep = 100;

async function removeIfPresent(path: string): Promise<void> {
  try {
    await unlink(path);
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== "ENOENT") throw error;
  }
}

export async function removeExpiredReviews(
  pool: Pool,
  files: ReviewStorage,
  now: Date,
): Promise<number> {
  await files.initialize();
  const expired = await pool.query<{ review_id: string }>(
    `SELECT review_id FROM review_stages WHERE expires_at <= $1
     ORDER BY expires_at LIMIT $2`,
    [now, maxRowsPerSweep],
  );
  let removedRows = 0;
  const quota = new UploadQuota({});
  for (const row of expired.rows) {
    await files.remove(row.review_id);
    const client = await pool.connect();
    try {
      await client.query("BEGIN");
      await client.query("SELECT pg_advisory_xact_lock(1947202612)");
      const deleted = await client.query<{
        capture_id: string | null;
        state: string;
      }>(
        "DELETE FROM review_stages WHERE review_id=$1 AND expires_at <= $2 RETURNING capture_id,state",
        [row.review_id, now],
      );
      const removed = deleted.rows[0];
      if (removed?.capture_id && removed.state !== "promoted") {
        await quota.releaseReviewInTransaction(
          client,
          row.review_id,
          removed.capture_id,
        );
      }
      await client.query("COMMIT");
      removedRows += deleted.rowCount ?? 0;
    } catch (error) {
      await client.query("ROLLBACK");
      throw error;
    } finally {
      client.release();
    }
  }

  if (!(files instanceof ReviewFiles)) return removedRows;

  let removedOrphans = 0;
  for (const name of await readdir(files.directoryPath())) {
    if (removedOrphans >= maxOrphansPerSweep) break;
    const isPart = name.endsWith(".part");
    const isJpeg = name.endsWith(".jpg");
    const png = name.match(
      /^([a-f0-9-]{36})\.(sift_similarity|ecc_rigid|sift_perspective)\.png$/,
    );
    const temporaryPng = name.match(
      /^([a-f0-9-]{36})\.(sift_similarity|ecc_rigid|sift_perspective)\.[a-f0-9-]{36}\.png$/,
    );
    if (!isPart && !isJpeg && !png && !temporaryPng) continue;
    const id = png?.[1] ?? temporaryPng?.[1] ?? name.slice(0, isPart ? -5 : -4);
    if (!validId(id)) continue;
    const path = join(files.directoryPath(), name);
    let modifiedAt: number;
    try {
      const stat = await lstat(path);
      if (!stat.isFile()) continue;
      modifiedAt = stat.mtimeMs;
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code === "ENOENT") continue;
      throw error;
    }
    if (now.getTime() - modifiedAt < expiryMilliseconds) continue;
    if (isJpeg || png || temporaryPng) {
      const row = await pool.query(
        "SELECT 1 FROM review_stages WHERE review_id=$1",
        [id],
      );
      if (row.rowCount) continue;
    }
    await removeIfPresent(path);
    removedOrphans++;
  }
  return removedRows;
}
