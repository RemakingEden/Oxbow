import type { Pool } from "pg";
import { installationId } from "../projects/installation.js";
import {
  maxFeedPageItems,
  maxSpotDescriptionLength,
} from "./contract_limits.js";
import {
  baselineSpotPosition,
  StorageFailure,
  validId,
  type Manifest,
} from "./manifest.js";
import type { PhotoStorage } from "./photo_storage.js";
import {
  receiptFor,
  type BaselineRow,
  type ObservationRow,
  type Receipt,
} from "./spot_records.js";

type SpotSummaryRow = Pick<
  BaselineRow,
  "spot_id" | "observation_id" | "metadata"
> & { contributor_id: string | null };
type HistorySummaryRow = Pick<ObservationRow, "observation_id" | "metadata"> & {
  contributor_id: string | null;
  received_iso: string;
};

export class SpotReader {
  constructor(
    private readonly pool: Pool,
    private readonly files: PhotoStorage,
  ) {}
  async description(spotId: string, isAdministrator = false) {
    if (!validId(spotId))
      throw new StorageFailure(400, "Invalid spot identifier");
    const row = (
      await this.pool.query<{
        description_markdown: string;
        description_revision: number;
      }>(
        "SELECT description_markdown, description_revision FROM spot_baselines WHERE spot_id=$1 AND state='complete' AND (removal_state='active' OR (removal_state='marked' AND purge_after>clock_timestamp() AND $2))",
        [spotId, isAdministrator],
      )
    ).rows[0];
    if (!row) throw new StorageFailure(404, "Spot not found");
    const id = await installationId(this.pool);
    if (!id) throw new StorageFailure(503, "Project temporarily unavailable");
    return {
      installationId: id,
      spotId,
      descriptionMarkdown: row.description_markdown,
      revision: row.description_revision,
    };
  }
  async updateDescription(
    spotId: string,
    descriptionMarkdown: string,
    expectedRevision: number,
  ) {
    if (!validId(spotId))
      throw new StorageFailure(400, "Invalid spot identifier");
    if (
      descriptionMarkdown.length > maxSpotDescriptionLength ||
      !Number.isInteger(expectedRevision) ||
      expectedRevision < 0
    ) {
      throw new StorageFailure(400, "Invalid spot description");
    }
    const row = (
      await this.pool.query<{
        description_markdown: string;
        description_revision: number;
      }>(
        "UPDATE spot_baselines SET description_markdown=$2, description_revision=description_revision+1 WHERE spot_id=$1 AND state='complete' AND removal_state='active' AND description_revision=$3 RETURNING description_markdown, description_revision",
        [spotId, descriptionMarkdown, expectedRevision],
      )
    ).rows[0];
    if (!row) {
      await this.description(spotId);
      throw new StorageFailure(
        409,
        "Spot description changed. Reload and try again.",
      );
    }
    const id = await installationId(this.pool);
    if (!id) throw new StorageFailure(503, "Project temporarily unavailable");
    return {
      installationId: id,
      spotId,
      descriptionMarkdown: row.description_markdown,
      revision: row.description_revision,
    };
  }
  async list(after?: string, limit = maxFeedPageItems) {
    if (
      (after !== undefined && !validId(after)) ||
      !Number.isInteger(limit) ||
      limit < 1 ||
      limit > maxFeedPageItems
    )
      throw new StorageFailure(400, "Invalid spot list query");
    const rows = (
      await this.pool.query<SpotSummaryRow>(
        "SELECT spot_id, observation_id, metadata, (SELECT contributor_id FROM observations o WHERE o.observation_id=spot_baselines.observation_id) AS contributor_id FROM spot_baselines WHERE state = 'complete' AND removal_state='active' AND ($1::uuid IS NULL OR spot_id > $1::uuid) ORDER BY spot_id LIMIT $2",
        [after ?? null, limit + 1],
      )
    ).rows;
    const selected = rows.slice(0, limit),
      id = await installationId(this.pool);
    if (!id) throw new StorageFailure(503, "Project temporarily unavailable");
    return {
      installationId: id,
      spots: selected.map((row) => ({
        spotId: row.spot_id,
        observationId: row.observation_id,
        ...(row.contributor_id ? { contributorId: row.contributor_id } : {}),
        name: row.metadata.name,
        position: baselineSpotPosition(row.metadata),
        capturedAt: row.metadata.capturedAt,
        image: row.metadata.image,
      })),
      nextCursor: rows.length > limit ? selected.at(-1)!.spot_id : null,
    };
  }
  async history(
    spotId: string,
    after?: string,
    limit = maxFeedPageItems,
    isAdministrator = false,
  ) {
    if (
      !validId(spotId) ||
      (after !== undefined && !validId(after)) ||
      !Number.isInteger(limit) ||
      limit < 1 ||
      limit > maxFeedPageItems
    )
      throw new StorageFailure(400, "Invalid photograph history query");
    const parent = (
      await this.pool.query<{ observation_id: string }>(
        "SELECT observation_id FROM spot_baselines WHERE spot_id=$1 AND state='complete' AND (removal_state='active' OR (removal_state='marked' AND purge_after>clock_timestamp() AND $2))",
        [spotId, isAdministrator],
      )
    ).rows[0];
    if (!parent) throw new StorageFailure(404, "Spot not found");
    if (
      after !== undefined &&
      !(
        await this.pool.query(
          "SELECT 1 FROM observations WHERE spot_id=$1 AND observation_id=$2 AND state='complete' AND publication_state='visible'",
          [spotId, after],
        )
      ).rowCount
    )
      throw new StorageFailure(400, "Invalid photograph history cursor");
    const rows = (
      await this.pool.query<HistorySummaryRow>(
        `SELECT observation_id, metadata, contributor_id,
       to_char(received_at AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.US"Z"') AS received_iso
       FROM observations WHERE spot_id=$1 AND state='complete' AND publication_state='visible' AND
       ($2::uuid IS NULL OR ((metadata->>'capturedAt')::timestamptz, observation_id) >
       (SELECT (metadata->>'capturedAt')::timestamptz, observation_id FROM observations
        WHERE spot_id=$1 AND observation_id=$2 AND state='complete' AND publication_state='visible'))
       ORDER BY (metadata->>'capturedAt')::timestamptz, observation_id LIMIT $3`,
        [spotId, after ?? null, limit + 1],
      )
    ).rows;
    const selected = rows.slice(0, limit),
      id = await installationId(this.pool);
    if (!id) throw new StorageFailure(503, "Project temporarily unavailable");
    return {
      installationId: id,
      spotId,
      referenceObservationId: parent.observation_id,
      observations: selected.map((row) => ({
        observationId: row.observation_id,
        ...(row.contributor_id ? { contributorId: row.contributor_id } : {}),
        capturedAt: row.metadata.capturedAt,
        receivedAt: row.received_iso,
        image: row.metadata.image,
      })),
      nextCursor: rows.length > limit ? selected.at(-1)!.observation_id : null,
    };
  }
  async getSpot(
    id: string,
    isAdministrator = false,
  ): Promise<{ metadata: Manifest; receipt: Receipt }> {
    if (!validId(id)) throw new StorageFailure(400, "Invalid spot identifier");
    const row = (
      await this.pool.query<BaselineRow>(
        "SELECT * FROM spot_baselines WHERE spot_id = $1 AND state = 'complete' AND (removal_state='active' OR (removal_state='marked' AND purge_after>clock_timestamp() AND $2))",
        [id, isAdministrator],
      )
    ).rows[0];
    if (!row) throw new StorageFailure(404, "Spot not found");
    try {
      await this.files.original(row.observation_id, row.metadata.image);
    } catch {
      throw new StorageFailure(503, "Photograph storage requires attention");
    }
    return {
      metadata: row.metadata,
      receipt: await receiptFor(row, this.pool),
    };
  }
  async getImage(
    id: string,
    isAdministrator = false,
  ): Promise<{ bytes: Buffer; receipt: Receipt }> {
    if (!validId(id))
      throw new StorageFailure(400, "Invalid observation identifier");
    const row = (
      await this.pool.query<ObservationRow>(
        "SELECT o.* FROM observations o JOIN spot_baselines s ON s.spot_id=o.spot_id WHERE o.observation_id = $1 AND o.state = 'complete' AND o.publication_state = 'visible' AND (s.removal_state='active' OR (s.removal_state='marked' AND s.purge_after>clock_timestamp() AND $2))",
        [id, isAdministrator],
      )
    ).rows[0];
    if (!row) throw new StorageFailure(404, "Observation not found");
    try {
      return {
        bytes: await this.files.original(id, row.metadata.image),
        receipt: await receiptFor(row, this.pool),
      };
    } catch {
      throw new StorageFailure(503, "Photograph storage requires attention");
    }
  }
}
