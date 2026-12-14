import type { Pool, PoolClient } from "pg";
import { installationId } from "../projects/installation.js";
import { maxFeedPageItems } from "./contract_limits.js";
import {
  baselineSpotPosition,
  StorageFailure,
  validId,
  type Manifest,
} from "./manifest.js";

interface RemovedRow {
  spot_id: string;
  observation_id: string;
  metadata: Manifest;
  removal_state: "active" | "marked" | "purging";
  recycled_at: Date | null;
  purge_after: Date | null;
  state: "pending" | "complete";
}

export class SpotRemoval {
  constructor(
    private readonly pool: Pool,
    private readonly removalDays: number,
  ) {}

  private async locked<T>(
    spotId: string,
    action: (client: PoolClient) => Promise<T>,
  ): Promise<T> {
    if (!validId(spotId))
      throw new StorageFailure(400, "Invalid spot identifier");
    const client = await this.pool.connect();
    let discardClient = false;
    try {
      await client.query("SELECT pg_advisory_lock(hashtextextended($1, 0))", [
        `spot:${spotId}`,
      ]);
      await client.query("BEGIN");
      try {
        const value = await action(client);
        await client.query("COMMIT");
        return value;
      } catch (error) {
        try {
          await client.query("ROLLBACK");
        } catch {
          discardClient = true;
          console.error(
            "Spot removal rollback failed; database client discarded",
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
          console.error(
            "Spot removal unlock failed; database client discarded",
          );
        }
      }
      client.release(discardClient);
    }
  }

  private async row(client: PoolClient, spotId: string): Promise<RemovedRow> {
    const row = (
      await client.query<RemovedRow>(
        "SELECT spot_id, observation_id, metadata, removal_state, recycled_at, purge_after, state FROM spot_baselines WHERE spot_id=$1 FOR UPDATE",
        [spotId],
      )
    ).rows[0];
    if (!row) throw new StorageFailure(404, "Spot not found");
    return row;
  }

  private response(row: RemovedRow) {
    return {
      spotId: row.spot_id,
      observationId: row.observation_id,
      name: row.metadata.name,
      position: baselineSpotPosition(row.metadata),
      capturedAt: row.metadata.capturedAt,
      image: row.metadata.image,
      recycledAt: row.recycled_at!.toISOString(),
      purgeAfter: row.purge_after!.toISOString(),
    };
  }

  async mark(spotId: string): Promise<ReturnType<SpotRemoval["response"]>> {
    return this.locked(spotId, async (client) => {
      const row = await this.row(client, spotId);
      if (row.removal_state === "purging")
        throw new StorageFailure(410, "Spot is being permanently removed");
      if (row.removal_state === "marked") {
        if (!row.purge_after || row.purge_after <= new Date())
          throw new StorageFailure(410, "Spot can no longer be restored");
        return this.response(row);
      }
      if (
        row.state !== "complete" ||
        (
          await client.query(
            "SELECT 1 FROM observations WHERE spot_id=$1 AND (state<>'complete' OR publication_state<>'visible') LIMIT 1",
            [spotId],
          )
        ).rowCount
      )
        throw new StorageFailure(
          409,
          "Spot has an upload in progress. Retry later.",
        );
      const updated = (
        await client.query<RemovedRow>(
          "UPDATE spot_baselines SET removal_state='marked', recycled_at=clock_timestamp(), purge_after=clock_timestamp()+($2::integer * interval '1 day') WHERE spot_id=$1 RETURNING spot_id, observation_id, metadata, removal_state, recycled_at, purge_after, state",
          [spotId, this.removalDays],
        )
      ).rows[0]!;
      return this.response(updated);
    });
  }

  async restore(spotId: string): Promise<{ spotId: string; restored: true }> {
    return this.locked(spotId, async (client) => {
      const row = await this.row(client, spotId).catch(
        async (error: unknown) => {
          if (
            error instanceof StorageFailure &&
            error.statusCode === 404 &&
            (
              await client.query(
                "SELECT 1 FROM purged_spots WHERE spot_id=$1",
                [spotId],
              )
            ).rowCount
          )
            throw new StorageFailure(410, "Spot can no longer be restored");
          throw error;
        },
      );
      if (row.removal_state === "active") return { spotId, restored: true };
      if (
        row.removal_state === "purging" ||
        !row.purge_after ||
        row.purge_after <= new Date()
      )
        throw new StorageFailure(410, "Spot can no longer be restored");
      await client.query(
        "UPDATE spot_baselines SET removal_state='active', recycled_at=NULL, purge_after=NULL WHERE spot_id=$1",
        [spotId],
      );
      return { spotId, restored: true };
    });
  }

  async requestPurge(
    spotId: string,
  ): Promise<{ spotId: string; purging: true }> {
    return this.locked(spotId, async (client) => {
      const row = await this.row(client, spotId).catch(
        async (error: unknown) => {
          if (
            error instanceof StorageFailure &&
            error.statusCode === 404 &&
            (
              await client.query(
                "SELECT 1 FROM purged_spots WHERE spot_id=$1",
                [spotId],
              )
            ).rowCount
          )
            return null;
          throw error;
        },
      );
      if (!row) return { spotId, purging: true };
      if (row.removal_state === "active")
        throw new StorageFailure(409, "Mark the spot before permanent removal");
      if (row.removal_state === "marked")
        await client.query(
          "UPDATE spot_baselines SET removal_state='purging' WHERE spot_id=$1",
          [spotId],
        );
      return { spotId, purging: true };
    });
  }

  async list(after?: string, limit = maxFeedPageItems) {
    if (
      (after !== undefined && !validId(after)) ||
      !Number.isInteger(limit) ||
      limit < 1 ||
      limit > maxFeedPageItems
    )
      throw new StorageFailure(400, "Invalid removed spot list query");
    const rows = (
      await this.pool.query<RemovedRow>(
        "SELECT spot_id, observation_id, metadata, removal_state, recycled_at, purge_after, state FROM spot_baselines WHERE removal_state='marked' AND purge_after>clock_timestamp() AND ($1::uuid IS NULL OR spot_id>$1::uuid) ORDER BY spot_id LIMIT $2",
        [after ?? null, limit + 1],
      )
    ).rows;
    const id = await installationId(this.pool);
    if (!id) throw new StorageFailure(503, "Project temporarily unavailable");
    const selected = rows.slice(0, limit);
    return {
      installationId: id,
      spots: selected.map((row) => this.response(row)),
      nextCursor: rows.length > limit ? selected.at(-1)!.spot_id : null,
    };
  }
}
