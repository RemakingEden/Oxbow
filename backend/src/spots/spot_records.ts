import type { Pool, PoolClient } from "pg";
import { installationId } from "../projects/installation.js";
import { StorageFailure, type Manifest } from "./manifest.js";

export interface BaselineRow {
  spot_id: string;
  observation_id: string;
  metadata: Manifest;
  fingerprint: string;
  staged_name: string;
  state: string;
  removal_state: "active" | "marked" | "purging";
  received_at: Date;
  publication_state?: "processing" | "visible" | "deleting";
}

export interface ObservationRow extends BaselineRow {
  kind: "baseline" | "repeat";
}

export interface Receipt {
  installationId: string;
  spotId: string;
  observationId: string;
  checksum: string;
  length: number;
  mediaType: string;
  receivedAt: string;
  state: "complete";
  publicationState: "processing" | "visible";
}

export async function receiptFor(
  row: BaselineRow,
  connection: Pool | PoolClient,
): Promise<Receipt> {
  if (row.publication_state === "deleting")
    throw new StorageFailure(410, "Photograph is being permanently removed");
  const projectInstallationId = await installationId(connection);
  if (!projectInstallationId)
    throw new StorageFailure(503, "Project temporarily unavailable");
  return {
    installationId: projectInstallationId,
    spotId: row.spot_id,
    observationId: row.observation_id,
    ...row.metadata.image,
    receivedAt: row.received_at.toISOString(),
    state: "complete",
    publicationState: row.publication_state ?? "visible",
  };
}
