import type { Pool, PoolClient } from "pg";
import { PublicationCooldownExceeded } from "../limits/publication_cooldown.js";
import type { Config } from "../config.js";
import { WorkStore, type ReviewOutcome } from "../stabilisation/work_store.js";
import type { PhotoStorage } from "./photo_storage.js";
import { SpotReader } from "./spot_reader.js";
import {
  receiptFor,
  type BaselineRow,
  type ObservationRow,
  type Receipt,
} from "./spot_records.js";
import { maxFeedPageItems } from "./contract_limits.js";
export type { Receipt } from "./spot_records.js";
import {
  baselineSpotPosition,
  StorageFailure,
  parseManifest,
  fingerprint,
  validId,
  verifyBytes,
  type Manifest,
} from "./manifest.js";

export class SpotStorage {
  private readonly unusableClients = new WeakSet<PoolClient>();
  constructor(
    private readonly pool: Pool,
    private readonly files: PhotoStorage,
    stabilisation: Config["stabilisation"] = {
      enabled: false,
      methods: ["sift_similarity"],
      defaultMethod: "original",
      showOnlyReadyDefault: false,
    },
    private readonly minPublicationIntervalSeconds = 0,
  ) {
    this.reader = new SpotReader(pool, files);
    this.stabilisation = stabilisation;
    this.work = new WorkStore(pool, stabilisation);
  }
  private readonly reader: SpotReader;
  private readonly stabilisation: Config["stabilisation"];
  private readonly work: WorkStore;
  private async cooldownSeconds(
    client: Pool | PoolClient,
    spotId: string,
  ): Promise<number> {
    if (this.minPublicationIntervalSeconds === 0) return 0;
    const latest = await client.query<{ received_at: Date | null }>(
      "SELECT MAX(received_at) AS received_at FROM observations WHERE spot_id=$1 AND state='complete'",
      [spotId],
    );
    const receivedAt = latest.rows[0]?.received_at;
    if (!receivedAt) return 0;
    return Math.max(
      0,
      Math.ceil(
        (receivedAt.getTime() +
          this.minPublicationIntervalSeconds * 1000 -
          Date.now()) /
          1000,
      ),
    );
  }

  async captureAvailability(spotId: string, isAdministrator = false) {
    if (!validId(spotId))
      throw new StorageFailure(400, "Invalid spot identifier");
    const spot = await this.pool.query(
      "SELECT 1 FROM spot_baselines WHERE spot_id=$1 AND state='complete' AND (removal_state='active' OR (removal_state='marked' AND purge_after>clock_timestamp() AND $2))",
      [spotId, isAdministrator],
    );
    if (!spot.rowCount) throw new StorageFailure(404, "Spot not found");
    return {
      retryAfterSeconds: isAdministrator
        ? 0
        : await this.cooldownSeconds(this.pool, spotId),
    };
  }
  description(spotId: string, isAdministrator = false) {
    return this.reader.description(spotId, isAdministrator);
  }
  updateDescription(
    spotId: string,
    descriptionMarkdown: string,
    expectedRevision: number,
  ) {
    return this.reader.updateDescription(
      spotId,
      descriptionMarkdown,
      expectedRevision,
    );
  }
  private async locked<T>(
    spotId: string,
    observationId: string,
    operation: (client: PoolClient) => Promise<T>,
  ): Promise<T> {
    const client = await this.pool.connect();
    try {
      for (const key of ["spot:" + spotId, "observation:" + observationId]) {
        if (
          !(
            await client.query(
              "SELECT pg_try_advisory_lock(hashtextextended($1, 0)) AS locked",
              [key],
            )
          ).rows[0].locked
        )
          throw new StorageFailure(
            503,
            "Upload is already in progress. Retry later.",
          );
      }
      return await operation(client);
    } finally {
      let destroy = this.unusableClients.delete(client);
      if (!destroy) {
        try {
          await client.query("SELECT pg_advisory_unlock_all()");
        } catch {
          console.error(
            "Upload advisory unlock failed; database client discarded",
          );
          destroy = true;
        }
      }
      client.release(destroy);
    }
  }
  private async transaction<T>(
    client: PoolClient,
    action: () => Promise<T>,
  ): Promise<T> {
    await client.query("BEGIN");
    try {
      const result = await action();
      await client.query("COMMIT");
      return result;
    } catch (error) {
      try {
        await client.query("ROLLBACK");
      } catch {
        this.unusableClients.add(client);
        console.error("Upload rollback failed; database client discarded");
      }
      throw error;
    }
  }
  private async complete(
    client: PoolClient,
    row: ObservationRow,
    reviewOutcomes: readonly ReviewOutcome[] = [],
  ): Promise<void> {
    await this.files.publish(
      row.staged_name,
      row.observation_id,
      row.metadata.image,
    );
    await this.transaction(client, async () => {
      const needsStabilisation =
        row.kind === "repeat" && this.stabilisation.enabled;
      if (needsStabilisation) {
        const referenceObservationId = row.metadata.referenceObservationId;
        if (!referenceObservationId) {
          throw new StorageFailure(503, "Repeat reference requires attention");
        }
        await client.query(
          `UPDATE observations SET state = 'complete',
           publication_state = 'processing',
           publication_deadline = clock_timestamp() + interval '30 minutes'
           WHERE observation_id = $1`,
          [row.observation_id],
        );
        await this.work.enqueueRequired(
          client,
          {
            observationId: row.observation_id,
            spotId: row.spot_id,
            referenceObservationId,
          },
          reviewOutcomes,
        );
        await this.work.publishIfSettled(client, row.observation_id);
      } else {
        await client.query(
          "UPDATE observations SET state = 'complete' WHERE observation_id = $1",
          [row.observation_id],
        );
      }
      if (row.kind === "baseline")
        await client.query(
          "UPDATE spot_baselines SET state = 'complete' WHERE spot_id = $1",
          [row.spot_id],
        );
    });
    row.state = "complete";
    row.publication_state = (
      await client.query<{ publication_state: "processing" | "visible" }>(
        "SELECT publication_state FROM observations WHERE observation_id=$1",
        [row.observation_id],
      )
    ).rows[0]!.publication_state;
  }
  save(
    spotId: string,
    value: unknown,
    bytes: Buffer,
    reserveQuota?: () => Promise<void>,
    author: string | null = null,
  ): Promise<Receipt> {
    return this.saveCapture(
      spotId,
      undefined,
      value,
      bytes,
      "baseline",
      undefined,
      [],
      false,
      reserveQuota,
      author,
    );
  }
  saveRepeat(
    spotId: string,
    observationId: string,
    value: unknown,
    bytes: Buffer,
    isAdministrator = false,
    reserveQuota?: () => Promise<void>,
    author: string | null = null,
  ): Promise<Receipt> {
    return this.saveCapture(
      spotId,
      observationId,
      value,
      bytes,
      "repeat",
      undefined,
      [],
      isAdministrator,
      reserveQuota,
      author,
    );
  }

  async promoteReview(
    spotId: string,
    value: unknown,
    reviewId: string,
    reviewBytes: Buffer,
    repeat: boolean,
    reviewOutcomes: readonly ReviewOutcome[],
    isAdministrator = false,
    author: string | null = null,
  ): Promise<Receipt> {
    const metadata = parseManifest(value, { repeat });
    const staged = await this.files.stageFromReview(
      reviewId,
      reviewBytes,
      metadata.image,
    );
    let result: Receipt;
    try {
      result = await this.saveCapture(
        spotId,
        repeat ? metadata.observationId : undefined,
        value,
        undefined,
        repeat ? "repeat" : "baseline",
        staged,
        reviewOutcomes,
        isAdministrator,
        undefined,
        author,
      );
    } catch (error) {
      if (
        error instanceof PublicationCooldownExceeded ||
        (error instanceof StorageFailure && error.statusCode === 410)
      ) {
        try {
          await this.files.removeStage(staged);
        } catch {
          console.error("Rejected review promotion stage cleanup failed");
        }
      }
      throw error;
    }
    await this.files.removeStage(staged);
    return result;
  }
  private async saveCapture(
    spotId: string,
    observationId: string | undefined,
    value: unknown,
    bytes: Buffer | undefined,
    kind: ObservationRow["kind"],
    reviewedStage?: string,
    reviewOutcomes: readonly ReviewOutcome[] = [],
    isAdministrator = false,
    reserveQuota?: () => Promise<void>,
    author: string | null = null,
  ): Promise<Receipt> {
    if (
      !validId(spotId) ||
      (observationId !== undefined && !validId(observationId))
    )
      throw new StorageFailure(400, "Invalid capture identifier");
    const metadata = parseManifest(value, { repeat: kind === "repeat" });
    if (observationId !== undefined && observationId !== metadata.observationId)
      throw new StorageFailure(
        400,
        "Observation identifier does not match metadata",
      );
    if (bytes) verifyBytes(bytes, metadata.image);
    else if (!reviewedStage)
      throw new StorageFailure(400, "Photograph bytes are missing");
    const identity = fingerprint(metadata);
    return this.locked(spotId, metadata.observationId, async (client) => {
      const parent = (
        await client.query<BaselineRow>(
          "SELECT * FROM spot_baselines WHERE spot_id = $1",
          [spotId],
        )
      ).rows[0];
      if (parent && parent.removal_state !== "active")
        throw new StorageFailure(410, "Spot is being removed");
      if (
        !parent &&
        (
          await client.query("SELECT 1 FROM purged_spots WHERE spot_id=$1", [
            spotId,
          ])
        ).rowCount
      )
        throw new StorageFailure(410, "Spot has been permanently removed");
      if (
        (
          await client.query(
            "SELECT 1 FROM purged_observations WHERE observation_id=$1",
            [metadata.observationId],
          )
        ).rowCount
      )
        throw new StorageFailure(
          410,
          "Photograph has been permanently removed",
        );
      let row = (
        await client.query<ObservationRow>(
          "SELECT * FROM observations WHERE observation_id = $1",
          [metadata.observationId],
        )
      ).rows[0];
      if (row?.publication_state === "deleting")
        throw new StorageFailure(
          410,
          "Photograph is being permanently removed",
        );
      if (
        row &&
        (row.spot_id !== spotId ||
          row.kind !== kind ||
          row.fingerprint !== identity)
      )
        throw new StorageFailure(
          409,
          "Spot or observation identifier already contains different data",
        );
      if (kind === "repeat") {
        if (!parent || parent.state !== "complete")
          throw new StorageFailure(404, "Completed photo spot not found");
        if (
          metadata.referenceObservationId !== parent.observation_id ||
          metadata.name !== parent.metadata.name ||
          metadata.spotPosition?.latitude !==
            baselineSpotPosition(parent.metadata).latitude ||
          metadata.spotPosition?.longitude !==
            baselineSpotPosition(parent.metadata).longitude
        )
          throw new StorageFailure(
            409,
            "Repeat reference does not match this photo spot",
          );
      } else if (parent && parent.observation_id !== metadata.observationId) {
        throw new StorageFailure(409, "Spot already has its first photograph");
      }
      if (
        kind === "repeat" &&
        !row &&
        !isAdministrator &&
        this.minPublicationIntervalSeconds > 0
      ) {
        const retryAfterSeconds = await this.cooldownSeconds(client, spotId);
        if (retryAfterSeconds > 0)
          throw new PublicationCooldownExceeded(retryAfterSeconds);
      }
      if (row?.state !== "complete") await reserveQuota?.();
      if (row) {
        if (row.state !== "complete") {
          try {
            await this.complete(client, row);
          } catch (error) {
            if (
              (error as NodeJS.ErrnoException).code !== "ENOENT" &&
              !(error instanceof StorageFailure && error.statusCode === 503)
            )
              throw error;
            row.staged_name = reviewedStage ?? (await this.files.stage(bytes!));
            await this.transaction(client, async () => {
              await client.query(
                "UPDATE observations SET staged_name = $2 WHERE observation_id = $1",
                [row!.observation_id, row!.staged_name],
              );
              if (kind === "baseline")
                await client.query(
                  "UPDATE spot_baselines SET staged_name = $2 WHERE spot_id = $1",
                  [spotId, row!.staged_name],
                );
            });
            await this.complete(client, row, reviewOutcomes);
          }
        }
      } else {
        const staged = reviewedStage ?? (await this.files.stage(bytes!));
        row = await this.transaction(client, async () => {
          if (kind === "baseline") {
            await client.query(
              "INSERT INTO spot_baselines (spot_id,observation_id,metadata,fingerprint,staged_name,description_markdown,state) VALUES ($1,$2,$3,$4,$5,$6,'pending')",
              [
                spotId,
                metadata.observationId,
                metadata,
                identity,
                staged,
                metadata.descriptionMarkdown ?? "",
              ],
            );
          }
          return (
            await client.query<ObservationRow>(
              "INSERT INTO observations (spot_id,observation_id,kind,metadata,fingerprint,staged_name,contributor_id,state,received_at) VALUES ($1,$2,$3,$4,$5,$6,$7,'pending',CASE WHEN $3 = 'baseline' THEN (SELECT received_at FROM spot_baselines WHERE spot_id = $1) ELSE clock_timestamp() END) RETURNING *",
              [
                spotId,
                metadata.observationId,
                kind,
                metadata,
                identity,
                staged,
                author,
              ],
            )
          ).rows[0]!;
        });
        await this.complete(client, row, reviewOutcomes);
      }
      await this.files.original(row.observation_id, row.metadata.image);
      return receiptFor(row, client);
    });
  }
  async reconcile(): Promise<void> {
    await this.files.initialize();
    const pending = await this.pool.query<ObservationRow>(
      "SELECT * FROM observations WHERE state = 'pending'",
    );
    for (const row of pending.rows) {
      try {
        await this.locked(row.spot_id, row.observation_id, async (client) => {
          const current = (
            await client.query<ObservationRow>(
              "SELECT * FROM observations WHERE observation_id = $1",
              [row.observation_id],
            )
          ).rows[0];
          if (current?.state === "pending")
            await this.complete(client, current);
        });
      } catch {
        console.error(
          "An incomplete photograph requires retry or storage repair",
        );
      }
    }
  }
  list(after?: string, limit = maxFeedPageItems) {
    return this.reader.list(after, limit);
  }
  history(
    spotId: string,
    after?: string,
    limit = maxFeedPageItems,
    isAdministrator = false,
  ) {
    return this.reader.history(spotId, after, limit, isAdministrator);
  }
  getSpot(
    id: string,
    isAdministrator = false,
  ): Promise<{ metadata: Manifest; receipt: Receipt }> {
    return this.reader.getSpot(id, isAdministrator);
  }
  getImage(
    id: string,
    isAdministrator = false,
  ): Promise<{ bytes: Buffer; receipt: Receipt }> {
    return this.reader.getImage(id, isAdministrator);
  }
  publishIfSettled(observationId: string): Promise<void> {
    return this.work.publishObservationIfSettled(observationId);
  }
}
