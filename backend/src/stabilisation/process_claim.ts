import { readFile, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { Pool } from "pg";
import type { PhotoStorage } from "../spots/photo_storage.js";
import type { Manifest } from "../spots/manifest.js";
import type { ProcessorResult } from "./processor_result.js";
import type { DerivedStorage } from "./derived_storage.js";
import { verifyGeneratedPng } from "./derived_files.js";
import { ClaimStore, derivedRelativePath, type Claim } from "./claim_store.js";
import { workerErrorDetails } from "./worker_diagnostics.js";

export type ClaimProcessor = (
  referencePath: string,
  sourcePath: string,
  method: Claim["method"],
  outputPath: string,
) => Promise<ProcessorResult>;

interface OriginalRow {
  observation_id: string;
  metadata: Manifest;
}

export async function processClaim(
  pool: Pool,
  claims: ClaimStore,
  photos: PhotoStorage,
  derived: DerivedStorage,
  processor: ClaimProcessor,
  claim: Claim,
): Promise<void> {
  const directory = await mkdtemp(join(tmpdir(), "arta-alignment-"));
  const sourcePath = join(directory, "source.jpg");
  const referencePath = join(directory, "reference.jpg");
  const outputPath = join(directory, "output.png");
  const relativePath = derivedRelativePath(claim);
  try {
    const rows = (
      await pool.query<OriginalRow>(
        "SELECT observation_id, metadata FROM observations WHERE observation_id = ANY($1::uuid[]) AND state = 'complete'",
        [[claim.observationId, claim.referenceObservationId]],
      )
    ).rows;
    const source = rows.find(
      (row) => row.observation_id === claim.observationId,
    );
    const reference = rows.find(
      (row) => row.observation_id === claim.referenceObservationId,
    );
    if (!source || !reference) throw new Error("Claim source is unavailable");
    await writeFile(
      sourcePath,
      await photos.original(source.observation_id, source.metadata.image),
    );
    await writeFile(
      referencePath,
      await photos.original(reference.observation_id, reference.metadata.image),
    );
    const result = await processor(
      referencePath,
      sourcePath,
      claim.method,
      outputPath,
    );
    if (result.status === "rejected") {
      await claims.finish(claim, { kind: "rejected", code: result.code });
      console.log(
        JSON.stringify({
          event: "stabilisation_work_finished",
          method: claim.method,
          status: "rejected",
          code: result.code,
        }),
      );
      return;
    }
    const verified = await verifyGeneratedPng(outputPath);
    await derived.put(
      relativePath,
      await readFile(outputPath),
      verified.checksum,
    );
    const accepted = await claims.finish(claim, {
      kind: "succeeded",
      path: relativePath,
      checksum: verified.checksum,
      length: verified.length,
      coverage: result.coverage,
      diagnostics: result.diagnostics,
    });
    if (!accepted) await derived.remove(relativePath);
    console.log(
      JSON.stringify({
        event: "stabilisation_work_finished",
        method: claim.method,
        status: accepted ? "succeeded" : "claim_expired",
      }),
    );
  } catch (error) {
    console.error(
      JSON.stringify({
        event: "stabilisation_work_attempt_failed",
        method: claim.method,
        error: workerErrorDetails(error),
      }),
    );
    try {
      await claims.finish(claim, {
        kind: "transient",
        code: "processor_error",
      });
    } catch {
      console.error(
        `Stabilisation failure could not be recorded for work ${claim.workId}`,
      );
    }
  } finally {
    await rm(directory, { recursive: true, force: true });
  }
}
