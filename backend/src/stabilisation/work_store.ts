import type { Pool, PoolClient } from "pg";
import type { Config, StabilisationMethod } from "../config.js";

export interface RequiredObservation {
  observationId: string;
  spotId: string;
  referenceObservationId: string;
}

export interface ReviewOutcome {
  method: StabilisationMethod;
  algorithmVersion: number | null;
  status: "succeeded" | "rejected" | "unavailable" | "processing";
  failureCode: string | null;
  outputPath: string | null;
  outputChecksum: string | null;
  outputLength: number | null;
  coverage: number | null;
  diagnostics: Record<string, unknown> | null;
}

export const activeAlgorithmVersions: Readonly<
  Record<StabilisationMethod, number>
> = {
  sift_similarity: 2,
  ecc_rigid: 3,
  sift_perspective: 2,
};
const maxBackfillPerMethodPerPass = 50;

export class WorkStore {
  constructor(
    private readonly pool: Pool,
    private readonly config: Config["stabilisation"],
  ) {}

  async enqueueRequired(
    client: PoolClient,
    observation: RequiredObservation,
    reviewOutcomes: readonly ReviewOutcome[] = [],
  ): Promise<void> {
    for (const method of this.config.methods) {
      const reviewed = reviewOutcomes.find(
        (item) =>
          item.method === method &&
          item.algorithmVersion === activeAlgorithmVersions[method],
      );
      const succeeded =
        reviewed?.status === "succeeded" &&
        reviewed.outputPath != null &&
        reviewed.outputChecksum != null &&
        reviewed.outputLength != null &&
        reviewed.coverage != null &&
        reviewed.diagnostics != null;
      const failed =
        reviewed?.status === "rejected" || reviewed?.status === "unavailable";
      await client.query(
        `INSERT INTO stabilisation_work
         (observation_id, spot_id, reference_observation_id, method,
          algorithm_version, generation, status, required_for_publication,
          failure_code, output_path, output_checksum, output_length, coverage, diagnostics)
         VALUES ($1, $2, $3, $4, $5, 1, $6, true, $7, $8, $9, $10, $11, $12)
         ON CONFLICT (observation_id, method, algorithm_version, generation) DO NOTHING`,
        [
          observation.observationId,
          observation.spotId,
          observation.referenceObservationId,
          method,
          activeAlgorithmVersions[method],
          succeeded ? "succeeded" : failed ? "failed" : "pending",
          failed ? (reviewed?.failureCode ?? "review_unavailable") : null,
          succeeded ? reviewed.outputPath : null,
          succeeded ? reviewed.outputChecksum : null,
          succeeded ? reviewed.outputLength : null,
          succeeded ? reviewed.coverage : null,
          succeeded ? reviewed.diagnostics : null,
        ],
      );
    }
  }

  async publishIfSettled(
    client: Pool | PoolClient,
    observationId: string,
  ): Promise<void> {
    await client.query(
      `UPDATE observations SET publication_state = 'visible'
       WHERE observation_id = $1 AND state = 'complete'
         AND publication_state = 'processing'
         AND NOT EXISTS (
           SELECT 1 FROM stabilisation_work
           WHERE observation_id = $1 AND required_for_publication
             AND status IN ('pending', 'running')
         )`,
      [observationId],
    );
  }

  async publishObservationIfSettled(observationId: string): Promise<void> {
    await this.publishIfSettled(this.pool, observationId);
  }

  async reconcile(now: Date): Promise<void> {
    const client = await this.pool.connect();
    let discardClient = false;
    try {
      await client.query("BEGIN");
      const enabledMethods = this.config.enabled ? this.config.methods : [];
      await client.query(
        `UPDATE stabilisation_work
         SET status = 'cancelled', claim_token = NULL, lease_expires_at = NULL,
             failure_code = 'method_disabled', updated_at = $2
         WHERE status IN ('pending', 'running') AND NOT (method = ANY($1::text[]))`,
        [enabledMethods, now],
      );
      for (const method of enabledMethods) {
        await client.query(
          `UPDATE stabilisation_work
           SET status = 'failed', claim_token = NULL, lease_expires_at = NULL,
               failure_code = 'algorithm_changed', updated_at = $3
           WHERE method = $1 AND algorithm_version <> $2
             AND status IN ('pending', 'running')`,
          [method, activeAlgorithmVersions[method], now],
        );
      }
      await client.query(
        `UPDATE stabilisation_work AS work
         SET status = 'failed', claim_token = NULL, lease_expires_at = NULL,
             failure_code = 'publication_deadline', updated_at = $1
         FROM observations AS observation
         WHERE work.observation_id = observation.observation_id
           AND work.required_for_publication
           AND work.status IN ('pending', 'running')
           AND observation.publication_state = 'processing'
           AND observation.publication_deadline <= $1`,
        [now],
      );
      await client.query(
        `UPDATE observations AS observation SET publication_state = 'visible'
         WHERE observation.state = 'complete'
           AND observation.publication_state = 'processing'
           AND NOT EXISTS (
             SELECT 1 FROM stabilisation_work AS work
             WHERE work.observation_id = observation.observation_id
               AND work.required_for_publication
               AND work.status IN ('pending', 'running')
           )`,
      );
      for (const method of enabledMethods) {
        const algorithmVersion = activeAlgorithmVersions[method];
        await client.query(
          `INSERT INTO stabilisation_work
           (observation_id, spot_id, reference_observation_id, method,
            algorithm_version, generation, status, next_attempt_at)
           SELECT observation.observation_id, observation.spot_id,
                  baseline.observation_id, $1, $2,
                  COALESCE(latest.generation, 0) + 1, 'pending', $3
           FROM observations AS observation
           JOIN spot_baselines AS baseline ON baseline.spot_id = observation.spot_id
           LEFT JOIN LATERAL (
             SELECT generation, status, failure_code FROM stabilisation_work
             WHERE observation_id = observation.observation_id
               AND method = $1 AND algorithm_version = $2
             ORDER BY generation DESC LIMIT 1
           ) AS latest ON true
           WHERE observation.kind = 'repeat' AND observation.state = 'complete'
             AND observation.publication_state = 'visible'
             AND (latest.generation IS NULL OR latest.status = 'cancelled'
               OR (latest.generation = 1 AND latest.status = 'failed'
                 AND latest.failure_code = 'publication_deadline'))
           ORDER BY observation.received_at, observation.observation_id
           LIMIT $4 ON CONFLICT DO NOTHING`,
          [method, algorithmVersion, now, maxBackfillPerMethodPerPass],
        );
      }
      await client.query("COMMIT");
    } catch (error) {
      try {
        await client.query("ROLLBACK");
      } catch {
        discardClient = true;
        console.error(
          "Stabilisation reconciliation rollback failed; client discarded",
        );
      }
      throw error;
    } finally {
      client.release(discardClient);
    }
  }
}
