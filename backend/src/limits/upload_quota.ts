import type { Pool, PoolClient } from "pg";
import { StorageFailure } from "../spots/manifest.js";

export interface UploadLimits {
  projectDailyUploadCount: number;
  projectDailyUploadBytes: number;
  spotDailyUploadCount: number;
  spotDailyUploadBytes: number;
}

export class UploadQuotaExceeded extends Error {
  constructor(public readonly retryAfterSeconds: number) {
    super("Daily photograph upload limit reached");
  }
}

export interface UploadReservation {
  captureId: string;
  spotId: string;
  checksum: string;
  imageBytes: number;
  now?: Date;
  reviewId?: string;
}

export class UploadQuota {
  private readonly limits: UploadLimits;

  constructor(limits: Partial<UploadLimits>) {
    this.limits = {
      projectDailyUploadCount: limits.projectDailyUploadCount ?? 0,
      projectDailyUploadBytes: limits.projectDailyUploadBytes ?? 0,
      spotDailyUploadCount: limits.spotDailyUploadCount ?? 0,
      spotDailyUploadBytes: limits.spotDailyUploadBytes ?? 0,
    };
  }

  preflight(pool: Pool, request: UploadReservation): Promise<void> {
    return this.check(pool, request, false);
  }

  reserve(pool: Pool, request: UploadReservation): Promise<void> {
    return this.check(pool, request, true);
  }

  private async check(
    pool: Pool,
    request: UploadReservation,
    persist: boolean,
  ): Promise<void> {
    if (Object.values(this.limits).every((limit) => limit === 0)) return;
    const now = request.now ?? new Date();
    const day = now.toISOString().slice(0, 10);
    const client = await pool.connect();
    try {
      await client.query("BEGIN");
      // One project-wide lock makes all four checks and the new row atomic.
      await client.query("SELECT pg_advisory_xact_lock(1947202612)");
      if (request.reviewId) {
        const review = await client.query<{ state: string }>(
          "SELECT state FROM review_stages WHERE review_id=$1",
          [request.reviewId],
        );
        if (
          review.rows[0]?.state === "canceled" ||
          review.rows[0]?.state === "promoted"
        ) {
          throw new StorageFailure(409, "Review identifier is unavailable");
        }
      }
      if (persist)
        await client.query(
          "DELETE FROM upload_reservations WHERE day < $1::date - interval '7 days'",
          [day],
        );
      const existing = await client.query<{
        spot_id: string;
        checksum: string;
        image_bytes: number;
        day: Date;
        review_id: string | null;
      }>(
        "SELECT spot_id, checksum, image_bytes, day, review_id FROM upload_reservations WHERE capture_id=$1",
        [request.captureId],
      );
      const prior = existing.rows[0];
      if (prior) {
        if (
          prior.spot_id !== request.spotId ||
          prior.checksum !== request.checksum ||
          prior.image_bytes !== request.imageBytes
        ) {
          throw new StorageFailure(
            409,
            "Capture ID already used for a different image",
          );
        }
        if (prior.day.toISOString().slice(0, 10) === day) {
          if (
            request.reviewId &&
            prior.review_id &&
            prior.review_id !== request.reviewId
          ) {
            throw new StorageFailure(
              409,
              "Capture ID belongs to another review",
            );
          }
          if (!request.reviewId && prior.review_id) {
            await client.query(
              "UPDATE upload_reservations SET review_id=NULL WHERE capture_id=$1",
              [request.captureId],
            );
          }
          await client.query("COMMIT");
          return;
        }
      }
      const totals = await client.query<{
        project_count: string;
        project_bytes: string;
        spot_count: string;
        spot_bytes: string;
      }>(
        `SELECT COUNT(*)::text AS project_count,
                COALESCE(SUM(image_bytes), 0)::text AS project_bytes,
                COUNT(*) FILTER (WHERE spot_id=$2)::text AS spot_count,
                COALESCE(SUM(image_bytes) FILTER (WHERE spot_id=$2), 0)::text AS spot_bytes
         FROM upload_reservations WHERE day=$1`,
        [day, request.spotId],
      );
      const total = totals.rows[0]!;
      const l = this.limits;
      if (
        (l.projectDailyUploadCount > 0 &&
          Number(total.project_count) + 1 > l.projectDailyUploadCount) ||
        (l.projectDailyUploadBytes > 0 &&
          Number(total.project_bytes) + request.imageBytes >
            l.projectDailyUploadBytes) ||
        (l.spotDailyUploadCount > 0 &&
          Number(total.spot_count) + 1 > l.spotDailyUploadCount) ||
        (l.spotDailyUploadBytes > 0 &&
          Number(total.spot_bytes) + request.imageBytes >
            l.spotDailyUploadBytes)
      ) {
        const nextMidnight = Date.parse(`${day}T00:00:00Z`) + 86_400_000;
        throw new UploadQuotaExceeded(
          Math.max(1, Math.ceil((nextMidnight - now.valueOf()) / 1000)),
        );
      }
      if (persist)
        await client.query(
          `INSERT INTO upload_reservations (capture_id, spot_id, checksum, image_bytes, day, review_id)
         VALUES ($1, $2, $3, $4, $5, $6)
         ON CONFLICT (capture_id) DO UPDATE SET day=EXCLUDED.day, review_id=EXCLUDED.review_id, reserved_at=clock_timestamp()`,
          [
            request.captureId,
            request.spotId,
            request.checksum,
            request.imageBytes,
            day,
            request.reviewId ?? null,
          ],
        );
      await client.query("COMMIT");
    } catch (error) {
      await client.query("ROLLBACK");
      throw error;
    } finally {
      client.release();
    }
  }

  async releaseReview(
    pool: Pool,
    reviewId: string,
    captureId: string,
  ): Promise<void> {
    const client = await pool.connect();
    try {
      await client.query("BEGIN");
      await this.releaseReviewInTransaction(client, reviewId, captureId);
      await client.query("COMMIT");
    } catch (error) {
      await client.query("ROLLBACK");
      throw error;
    } finally {
      client.release();
    }
  }

  async releaseReviewInTransaction(
    client: PoolClient,
    reviewId: string,
    captureId: string,
  ): Promise<void> {
    await client.query("SELECT pg_advisory_xact_lock(1947202612)");
    await client.query(
      "DELETE FROM upload_reservations WHERE review_id=$1 AND capture_id=$2",
      [reviewId, captureId],
    );
  }
}

export function readUploadLimits(env: NodeJS.ProcessEnv): UploadLimits {
  function limit(name: string): number {
    const raw = env[name] ?? "0";
    if (!/^(0|[1-9]\d*)$/.test(raw) || !Number.isSafeInteger(Number(raw))) {
      throw new Error(`${name} must be a nonnegative safe integer`);
    }
    return Number(raw);
  }
  return {
    projectDailyUploadCount: limit("PROJECT_DAILY_UPLOAD_COUNT"),
    projectDailyUploadBytes: limit("PROJECT_DAILY_UPLOAD_BYTES"),
    spotDailyUploadCount: limit("SPOT_DAILY_UPLOAD_COUNT"),
    spotDailyUploadBytes: limit("SPOT_DAILY_UPLOAD_BYTES"),
  };
}
