import type { Pool } from "pg";
import { constants } from "node:fs";
import { open } from "node:fs/promises";
import { join } from "node:path";
import { PhotoFiles } from "../spots/photo_files.js";
import { maxSpotDescriptionLength } from "../spots/contract_limits.js";
import { readDerivedImage } from "../stabilisation/derived_files.js";
import {
  fingerprint,
  parseManifest,
  validId,
  verifyBytes,
  type Manifest,
} from "../spots/manifest.js";

export class MaintenanceFailure extends Error {}
const postgresMajorVersionDivisor = 10_000;
export interface ObservationRow {
  observation_id: string;
  spot_id: string;
  contributor_id: string | null;
  kind: "baseline" | "repeat";
  metadata: Manifest;
  fingerprint: string;
  staged_name: string;
  state: "pending" | "complete";
  received_at: string;
  publication_state: "processing" | "visible" | "deleting";
  publication_deadline: string | null;
}
interface SpotBaselineRecord extends Omit<
  ObservationRow,
  "kind" | "contributor_id"
> {
  description_markdown: string;
  description_revision: number;
  removal_state: "active" | "marked" | "purging";
  recycled_at: string | null;
  purge_after: string | null;
}
export interface StabilisationWorkRow {
  work_id: number;
  observation_id: string;
  spot_id: string;
  reference_observation_id: string;
  method: string;
  algorithm_version: number;
  generation: number;
  status: string;
  required_for_publication: boolean;
  output_path: string | null;
  output_checksum: string | null;
  output_length: number | null;
}
export async function readProjectInventory(pool: Pool) {
  const client = await pool.connect();
  let discardClient = false;
  try {
    await client.query("BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY");
    await client.query("SET LOCAL TIME ZONE 'UTC'");
    const version = Number(
      (await client.query("SHOW server_version_num")).rows[0]
        .server_version_num,
    );
    if (Math.floor(version / postgresMajorVersionDivisor) !== 16)
      throw new MaintenanceFailure("Maintenance requires PostgreSQL 16");
    const versions = (
      await client.query<{ version: number }>(
        "SELECT version FROM schema_migrations ORDER BY version",
      )
    ).rows.map((row) => row.version);
    if (JSON.stringify(versions) !== "[1,2,3,4,5,6,7,8,9,10,11,12,13]")
      throw new MaintenanceFailure(
        "Unsupported project schema; use matching application version",
      );
    const installation = (
      await client.query<{ record: { id: string } }>(
        "SELECT to_jsonb(t) AS record FROM installation t ORDER BY id",
      )
    ).rows.map((row) => row.record);
    if (installation.length !== 1 || !validId(installation[0]!.id))
      throw new MaintenanceFailure("Invalid project installation identity");
    const baselines = (
      await client.query<{ record: SpotBaselineRecord }>(
        "SELECT to_jsonb(t) AS record FROM spot_baselines t ORDER BY spot_id",
      )
    ).rows.map((row) => row.record);
    const reports = (
      await client.query(
        `SELECT observation_id, reason,
                to_char(created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') AS created_at
         FROM photo_reports ORDER BY observation_id, reason`,
      )
    ).rows;
    const blocks = (
      await client.query("SELECT id FROM blocked_contributors ORDER BY id")
    ).rows;
    const observations = (
      await client.query<{ record: ObservationRow }>(
        "SELECT to_jsonb(t) AS record FROM observations t ORDER BY observation_id",
      )
    ).rows.map((row) => row.record);
    const stabilisationWork = (
      await client.query<{ record: StabilisationWorkRow }>(
        "SELECT to_jsonb(t) AS record FROM stabilisation_work t ORDER BY work_id",
      )
    ).rows.map((row) => row.record);
    const purgedObservations = (
      await client.query<{ observation_id: string }>(
        "SELECT observation_id FROM purged_observations ORDER BY observation_id",
      )
    ).rows.map((row) => row.observation_id);
    const parents = new Map(
      baselines.map((baseline) => [baseline.spot_id, baseline]),
    );
    if (
      baselines.some(
        (baseline) =>
          typeof baseline.description_markdown !== "string" ||
          baseline.description_markdown.length > maxSpotDescriptionLength ||
          !Number.isInteger(baseline.description_revision) ||
          baseline.description_revision < 0,
      )
    )
      throw new MaintenanceFailure("Spot description ledger requires repair");
    for (const row of observations) {
      const metadata = parseManifest(row.metadata, {
        repeat: row.kind === "repeat",
      });
      const parent = parents.get(row.spot_id);
      if (
        !validId(row.observation_id) ||
        !validId(row.spot_id) ||
        metadata.observationId !== row.observation_id ||
        !parent ||
        !["baseline", "repeat"].includes(row.kind) ||
        !["pending", "complete"].includes(row.state) ||
        !["processing", "visible", "deleting"].includes(
          row.publication_state,
        ) ||
        !/^[a-f0-9-]{36}\.part$/.test(row.staged_name) ||
        !validId(row.staged_name.slice(0, -5)) ||
        fingerprint(metadata) !== row.fingerprint
      )
        throw new MaintenanceFailure(
          "Project observation ledger requires repair",
        );
      if (row.kind === "baseline") {
        const {
          kind: _,
          contributor_id: _contributor,
          publication_state: _publicationState,
          publication_deadline: _publicationDeadline,
          ...baseline
        } = row;
        const {
          description_markdown: _descriptionMarkdown,
          description_revision: _descriptionRevision,
          removal_state: _removalState,
          recycled_at: _recycledAt,
          purge_after: _purgeAfter,
          ...immutableParent
        } = parent;
        if (fingerprint(baseline) !== fingerprint(immutableParent))
          throw new MaintenanceFailure(
            "Baseline and observation ledgers disagree",
          );
      } else if (
        parent.state !== "complete" ||
        metadata.referenceObservationId !== parent.observation_id ||
        metadata.name !== parent.metadata.name ||
        metadata.spotPosition?.latitude !==
          parent.metadata.position?.latitude ||
        metadata.spotPosition?.longitude !== parent.metadata.position?.longitude
      ) {
        throw new MaintenanceFailure("Repeat observation parent disagrees");
      }
    }
    if (
      baselines.some(
        (baseline) =>
          !observations.some(
            (observation) =>
              observation.kind === "baseline" &&
              observation.spot_id === baseline.spot_id,
          ),
      )
    )
      throw new MaintenanceFailure(
        "A baseline is missing from the observation ledger",
      );
    const knownObservations = new Map(
      observations.map((observation) => [
        observation.observation_id,
        observation,
      ]),
    );
    if (
      purgedObservations.some((id) => !validId(id) || knownObservations.has(id))
    )
      throw new MaintenanceFailure("Deleted photograph ledger requires repair");
    for (const work of stabilisationWork) {
      const observation = knownObservations.get(work.observation_id);
      const reference = knownObservations.get(work.reference_observation_id);
      if (
        !observation ||
        !reference ||
        observation.spot_id !== work.spot_id ||
        reference.spot_id !== work.spot_id ||
        reference.kind !== "baseline" ||
        observation.kind !== "repeat"
      ) {
        throw new MaintenanceFailure(
          "Stabilisation work ledger requires repair",
        );
      }
    }
    await client.query("COMMIT");
    return {
      installationId: installation[0]!.id,
      schemaVersions: versions,
      observations,
      stabilisationWork,
      counts: {
        baselines: baselines.length,
        observations: observations.length,
        pending: observations.filter(
          (observation) => observation.state === "pending",
        ).length,
      },
      digest: fingerprint({
        installation,
        versions,
        baselines,
        observations,
        stabilisationWork,
        purgedObservations,
        reports,
        blocks,
      }),
    };
  } catch (error) {
    try {
      await client.query("ROLLBACK");
    } catch {
      discardClient = true;
      console.error("Inventory rollback failed; database client discarded");
    }
    throw error;
  } finally {
    client.release(discardClient);
  }
}

export async function verifyProjectFiles(pool: Pool, root: string) {
  const inventory = await readProjectInventory(pool);
  const files = new PhotoFiles(root);
  for (const row of inventory.observations) {
    if (row.publication_state === "deleting") continue;
    try {
      await files.original(row.observation_id, row.metadata.image);
    } catch (error) {
      if (
        row.state !== "pending" ||
        (error as NodeJS.ErrnoException).code !== "ENOENT"
      )
        throw error;
      const staged = await open(
        join(root, "staging", row.staged_name),
        constants.O_RDONLY | constants.O_NOFOLLOW,
      );
      try {
        const stat = await staged.stat();
        if (!stat.isFile() || stat.size !== row.metadata.image.length)
          throw new MaintenanceFailure(
            "Pending photograph requires storage repair",
          );
        verifyBytes(await staged.readFile(), row.metadata.image);
      } finally {
        await staged.close();
      }
    }
  }
  for (const work of inventory.stabilisationWork) {
    if (
      inventory.observations.some(
        (row) =>
          row.observation_id === work.observation_id &&
          row.publication_state === "deleting",
      )
    )
      continue;
    if (work.status !== "succeeded") continue;
    if (
      !work.output_path?.startsWith(
        `stabilised/${work.spot_id}/${work.observation_id}/${work.method}/${work.algorithm_version}/${work.generation}/`,
      ) ||
      !work.output_checksum ||
      work.output_length == null
    ) {
      throw new MaintenanceFailure("Stabilised image record requires repair");
    }
    try {
      await readDerivedImage(
        root,
        work.output_path,
        work.output_checksum,
        work.output_length,
      );
    } catch {
      throw new MaintenanceFailure("Stabilised image file requires repair");
    }
  }
  return inventory;
}
