import type { Pool } from "pg";
import type { PhotoStorage } from "./photo_storage.js";
import type { ReviewStorage } from "../reviews/review_storage.js";
import type { DerivedStorage } from "../stabilisation/derived_storage.js";

interface CleanupRecord {
  observation_id: string;
  staged_name: string;
}
interface ReviewRecord {
  review_id: string;
}

export async function purgeDueSpots(
  pool: Pool,
  photos: PhotoStorage,
  reviews: ReviewStorage,
  derived: DerivedStorage,
  batchSize = 10,
): Promise<number> {
  const due = (
    await pool.query<{ spot_id: string }>(
      "SELECT spot_id FROM spot_baselines WHERE removal_state='purging' OR (removal_state='marked' AND purge_after<=clock_timestamp()) ORDER BY purge_after, spot_id LIMIT $1",
      [batchSize],
    )
  ).rows;
  let completed = 0;
  for (const { spot_id: spotId } of due) {
    const client = await pool.connect();
    let discardClient = false;
    try {
      const lock = (
        await client.query<{ locked: boolean }>(
          "SELECT pg_try_advisory_lock(hashtextextended($1, 0)) AS locked",
          [`spot:${spotId}`],
        )
      ).rows[0]?.locked;
      if (!lock) continue;
      await client.query("BEGIN");
      try {
        const row = (
          await client.query<{ removal_state: string; purge_after: Date }>(
            "SELECT removal_state, purge_after FROM spot_baselines WHERE spot_id=$1 FOR UPDATE",
            [spotId],
          )
        ).rows[0];
        if (
          !row ||
          (row.removal_state !== "purging" &&
            (row.removal_state !== "marked" || row.purge_after > new Date()))
        ) {
          await client.query("ROLLBACK");
          continue;
        }
        await client.query(
          "UPDATE spot_baselines SET removal_state='purging' WHERE spot_id=$1",
          [spotId],
        );
        await client.query("COMMIT");
      } catch (error) {
        try {
          await client.query("ROLLBACK");
        } catch {
          discardClient = true;
          console.error(
            "Spot purge rollback failed; database client discarded",
          );
        }
        throw error;
      }

      const observations = (
        await client.query<CleanupRecord>(
          "SELECT observation_id, staged_name FROM observations WHERE spot_id=$1",
          [spotId],
        )
      ).rows;
      const reviewRows = (
        await client.query<ReviewRecord>(
          "SELECT review_id FROM review_stages WHERE spot_id=$1",
          [spotId],
        )
      ).rows;
      // Files are removed before rows. A failed deletion leaves the purging row for retry.
      for (const row of observations) {
        await photos.removeOriginal(row.observation_id);
        await photos.removeStage(row.staged_name);
      }
      for (const row of reviewRows) await reviews.remove(row.review_id);
      await derived.removeSpot(spotId);

      await client.query("BEGIN");
      try {
        await client.query("DELETE FROM review_stages WHERE spot_id=$1", [
          spotId,
        ]);
        await client.query("DELETE FROM stabilisation_work WHERE spot_id=$1", [
          spotId,
        ]);
        await client.query("DELETE FROM upload_reservations WHERE spot_id=$1", [
          spotId,
        ]);
        await client.query(
          "INSERT INTO purged_observations (observation_id) SELECT observation_id FROM observations WHERE spot_id=$1 ON CONFLICT DO NOTHING",
          [spotId],
        );
        await client.query("DELETE FROM observations WHERE spot_id=$1", [
          spotId,
        ]);
        await client.query(
          "INSERT INTO purged_spots (spot_id) VALUES ($1) ON CONFLICT DO NOTHING",
          [spotId],
        );
        await client.query(
          "DELETE FROM spot_baselines WHERE spot_id=$1 AND removal_state='purging'",
          [spotId],
        );
        await client.query("COMMIT");
        completed++;
      } catch (error) {
        try {
          await client.query("ROLLBACK");
        } catch {
          discardClient = true;
          console.error(
            "Spot purge rollback failed; database client discarded",
          );
        }
        throw error;
      }
    } finally {
      if (!discardClient) {
        try {
          await client.query("SELECT pg_advisory_unlock_all()");
        } catch {
          discardClient = true;
          console.error("Spot purge unlock failed; database client discarded");
        }
      }
      client.release(discardClient);
    }
  }
  return completed;
}
