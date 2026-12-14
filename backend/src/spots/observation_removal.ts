import type { Pool, PoolClient } from "pg";
import type { PhotoStorage } from "./photo_storage.js";
import type { DerivedStorage } from "../stabilisation/derived_storage.js";
import { StorageFailure, validId } from "./manifest.js";

interface RemovalRow {
  observation_id: string;
  spot_id: string;
  staged_name: string;
  publication_state: string;
  kind: string;
}

export class ObservationRemoval {
  constructor(
    private readonly pool: Pool,
    private readonly photos: PhotoStorage,
    private readonly derived: DerivedStorage,
  ) {}

  async remove(spotId: string, observationId: string): Promise<void> {
    if (!validId(spotId) || !validId(observationId))
      throw new StorageFailure(400, "Invalid photograph identifier");
    const client = await this.pool.connect();
    let discardClient = false;
    try {
      await client.query("SELECT pg_advisory_lock(hashtextextended($1, 0))", [
        `spot:${spotId}`,
      ]);
      await client.query("BEGIN");
      try {
        const parent = (
          await client.query<{ removal_state: string }>(
            "SELECT removal_state FROM spot_baselines WHERE spot_id=$1 FOR UPDATE",
            [spotId],
          )
        ).rows[0];
        if (!parent || parent.removal_state !== "active")
          throw new StorageFailure(404, "Spot not found");
        const row = (
          await client.query<RemovalRow>(
            "SELECT observation_id, spot_id, staged_name, publication_state, kind FROM observations WHERE observation_id=$1 AND spot_id=$2 FOR UPDATE",
            [observationId, spotId],
          )
        ).rows[0];
        if (!row) {
          const purged = await client.query(
            "SELECT 1 FROM purged_observations WHERE observation_id=$1",
            [observationId],
          );
          if (!purged.rowCount)
            throw new StorageFailure(404, "Photograph not found");
        } else {
          if (row.kind === "baseline")
            throw new StorageFailure(
              409,
              "The first photograph anchors this spot",
            );
          if (
            row.publication_state !== "visible" &&
            row.publication_state !== "deleting"
          )
            throw new StorageFailure(409, "Photograph is still processing");
          await client.query(
            "UPDATE observations SET publication_state='deleting' WHERE observation_id=$1",
            [observationId],
          );
          await client.query(
            "UPDATE stabilisation_work SET status='cancelled', claim_token=NULL, lease_expires_at=NULL WHERE observation_id=$1 AND status IN ('pending','running')",
            [observationId],
          );
        }
        await client.query("COMMIT");
      } catch (error) {
        await rollback(client);
        throw error;
      }
      await this.purge(client, spotId, observationId);
    } finally {
      try {
        await client.query("SELECT pg_advisory_unlock_all()");
      } catch {
        discardClient = true;
      }
      client.release(discardClient);
    }
  }

  private async purge(
    client: PoolClient,
    spotId: string,
    observationId: string,
  ): Promise<boolean> {
    const row = (
      await client.query<RemovalRow>(
        "SELECT observation_id, spot_id, staged_name, publication_state, kind FROM observations WHERE observation_id=$1 AND spot_id=$2",
        [observationId, spotId],
      )
    ).rows[0];
    if (!row || row.publication_state !== "deleting") return false;
    // Keep the hidden database row until every storage deletion succeeds.
    await this.photos.removeOriginal(observationId);
    await this.photos.removeStage(row.staged_name);
    await this.derived.removeObservation(spotId, observationId);
    await client.query("BEGIN");
    try {
      await client.query(
        "DELETE FROM stabilisation_work WHERE observation_id=$1",
        [observationId],
      );
      await client.query(
        "DELETE FROM upload_reservations WHERE capture_id=$1",
        [observationId],
      );
      await client.query(
        "INSERT INTO purged_observations (observation_id) VALUES ($1) ON CONFLICT DO NOTHING",
        [observationId],
      );
      await client.query(
        "DELETE FROM observations WHERE observation_id=$1 AND publication_state='deleting'",
        [observationId],
      );
      await client.query("COMMIT");
      return true;
    } catch (error) {
      await rollback(client);
      throw error;
    }
  }

  async purgeDue(batchSize = 10): Promise<number> {
    const due = (
      await this.pool.query<{ observation_id: string; spot_id: string }>(
        "SELECT observation_id, spot_id FROM observations WHERE publication_state='deleting' ORDER BY observation_id LIMIT $1",
        [batchSize],
      )
    ).rows;
    let completed = 0;
    for (const row of due) {
      const client = await this.pool.connect();
      let discardClient = false;
      try {
        const lock = (
          await client.query<{ locked: boolean }>(
            "SELECT pg_try_advisory_lock(hashtextextended($1, 0)) AS locked",
            [`spot:${row.spot_id}`],
          )
        ).rows[0]?.locked;
        if (lock && (await this.purge(client, row.spot_id, row.observation_id)))
          completed++;
      } finally {
        try {
          await client.query("SELECT pg_advisory_unlock_all()");
        } catch {
          discardClient = true;
        }
        client.release(discardClient);
      }
    }
    return completed;
  }
}

async function rollback(client: PoolClient): Promise<void> {
  try {
    await client.query("ROLLBACK");
  } catch {
    console.error("Photograph deletion rollback failed");
  }
}
