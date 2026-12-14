import { randomUUID } from "node:crypto";
import type { Pool, PoolClient } from "pg";
import type { Config, StabilisationMethod } from "../config.js";
import { WorkStore, activeAlgorithmVersions } from "./work_store.js";
import { maxDerivedImageBytes } from "./derived_image_limits.js";

const leaseMilliseconds = 5 * 60_000;
const maxAttempts = 3;
const retryDelayMilliseconds = 10_000;
const maxExpiredClaimsPerPass = 50;
const maxDiagnosticsBytes = 16 * 1024;

export interface Claim {
  workId: string;
  observationId: string;
  spotId: string;
  referenceObservationId: string;
  method: StabilisationMethod;
  algorithmVersion: number;
  generation: number;
  attemptCount: number;
  claimToken: string;
}

export type ClaimOutcome =
  | { kind: "rejected"; code: string }
  | { kind: "transient"; code: string }
  | {
      kind: "succeeded";
      path: string;
      checksum: string;
      length: number;
      coverage: number;
      diagnostics: Record<string, unknown>;
    };

export function derivedRelativePath(claim: Claim): string {
  return `stabilised/${claim.spotId}/${claim.observationId}/${claim.method}/${claim.algorithmVersion}/${claim.generation}/${claim.claimToken}.png`;
}

function validateOutcome(claim: Claim, outcome: ClaimOutcome): void {
  if (outcome.kind === "succeeded") {
    if (
      outcome.path !== derivedRelativePath(claim) ||
      !/^[a-f0-9]{64}$/.test(outcome.checksum) ||
      !Number.isSafeInteger(outcome.length) ||
      outcome.length < 1 ||
      outcome.length > maxDerivedImageBytes ||
      !Number.isFinite(outcome.coverage) ||
      outcome.coverage < 0 ||
      outcome.coverage > 1 ||
      JSON.stringify(outcome.diagnostics).length > maxDiagnosticsBytes
    ) {
      throw new Error("Invalid derived image result");
    }
  } else if (!/^[a-z_]{1,64}$/.test(outcome.code)) {
    throw new Error("Invalid stabilisation failure code");
  }
}

interface WorkRow {
  work_id: string;
  observation_id: string;
  spot_id: string;
  reference_observation_id: string;
  method: StabilisationMethod;
  algorithm_version: number;
  generation: number;
  attempt_count: number;
}

export class ClaimStore {
  constructor(
    private readonly pool: Pool,
    private readonly configuration: Config["stabilisation"],
  ) {
    this.workStore = new WorkStore(pool, configuration);
  }

  private readonly workStore: WorkStore;
  private claimsIssued = 0;

  async metrics(now: Date): Promise<{
    pending: number;
    running: number;
    succeeded: number;
    failed: number;
    backfillPending: number;
    oldestPendingSeconds: number | null;
    oldestBackfillPendingSeconds: number | null;
  }> {
    const row = (
      await this.pool.query<{
        pending: number;
        running: number;
        succeeded: number;
        failed: number;
        backfill_pending: number;
        oldest_pending_seconds: number | null;
        oldest_backfill_pending_seconds: number | null;
      }>(
        `SELECT
           count(*) FILTER (WHERE status='pending')::integer AS pending,
           count(*) FILTER (WHERE status='running')::integer AS running,
           count(*) FILTER (WHERE status='succeeded')::integer AS succeeded,
           count(*) FILTER (WHERE status='failed')::integer AS failed,
           count(*) FILTER (WHERE status='pending' AND NOT required_for_publication)::integer AS backfill_pending,
           extract(epoch from ($1::timestamptz - min(created_at) FILTER (WHERE status='pending')))::double precision AS oldest_pending_seconds,
           extract(epoch from ($1::timestamptz - min(created_at) FILTER (WHERE status='pending' AND NOT required_for_publication)))::double precision AS oldest_backfill_pending_seconds
         FROM stabilisation_work`,
        [now],
      )
    ).rows[0];
    if (!row) {
      throw new Error("Stabilisation metrics query returned no row");
    }
    return {
      pending: row.pending,
      running: row.running,
      succeeded: row.succeeded,
      failed: row.failed,
      backfillPending: row.backfill_pending,
      oldestPendingSeconds: row.oldest_pending_seconds,
      oldestBackfillPendingSeconds: row.oldest_backfill_pending_seconds,
    };
  }

  private async withTransaction<T>(
    operation: (client: PoolClient) => Promise<T>,
  ): Promise<T> {
    const client = await this.pool.connect();
    let discardClient = false;
    try {
      await client.query("BEGIN");
      const result = await operation(client);
      await client.query("COMMIT");
      return result;
    } catch (error) {
      try {
        await client.query("ROLLBACK");
      } catch {
        discardClient = true;
        console.error("Stabilisation claim rollback failed; client discarded");
      }
      throw error;
    } finally {
      client.release(discardClient);
    }
  }

  async claim(now: Date): Promise<Claim | null> {
    if (!this.configuration.enabled) return null;
    return this.withTransaction(async (client) => {
      const expired = await client.query<{ observation_id: string }>(
        `WITH exhausted AS (
           SELECT work_id FROM stabilisation_work
           WHERE status = 'running' AND lease_expires_at <= $1
             AND attempt_count >= $2
           ORDER BY lease_expires_at, work_id LIMIT $3 FOR UPDATE SKIP LOCKED
         )
         UPDATE stabilisation_work AS work
         SET status = 'failed', failure_code = 'attempts_exhausted',
             claim_token = NULL, lease_expires_at = NULL, updated_at = $1
         FROM exhausted WHERE work.work_id = exhausted.work_id
         RETURNING work.observation_id`,
        [now, maxAttempts, maxExpiredClaimsPerPass],
      );
      for (const row of expired.rows) {
        await this.workStore.publishIfSettled(client, row.observation_id);
      }
      const methods = this.configuration.methods;
      const versions = methods.map((method) => activeAlgorithmVersions[method]);
      const preferBackfill = this.claimsIssued % 4 === 3;
      const candidate = (
        await client.query<WorkRow>(
          `SELECT work.* FROM stabilisation_work AS work
           JOIN unnest($2::text[], $3::integer[]) AS enabled(method, version)
             ON enabled.method = work.method AND enabled.version = work.algorithm_version
           WHERE work.attempt_count < $4 AND
             ((work.status = 'pending' AND work.next_attempt_at <= $1)
               OR (work.status = 'running' AND work.lease_expires_at <= $1))
           ORDER BY CASE WHEN work.required_for_publication = $5 THEN 0 ELSE 1 END,
                    work.next_attempt_at, work.work_id
           LIMIT 1 FOR UPDATE OF work SKIP LOCKED`,
          [now, methods, versions, maxAttempts, !preferBackfill],
        )
      ).rows[0];
      if (!candidate) return null;
      const claimToken = randomUUID();
      await client.query(
        `UPDATE stabilisation_work
         SET status = 'running', attempt_count = attempt_count + 1,
             claim_token = $2, lease_expires_at = $3, updated_at = $1
         WHERE work_id = $4`,
        [
          now,
          claimToken,
          new Date(now.getTime() + leaseMilliseconds),
          candidate.work_id,
        ],
      );
      this.claimsIssued++;
      return {
        workId: candidate.work_id,
        observationId: candidate.observation_id,
        spotId: candidate.spot_id,
        referenceObservationId: candidate.reference_observation_id,
        method: candidate.method,
        algorithmVersion: candidate.algorithm_version,
        generation: candidate.generation,
        attemptCount: candidate.attempt_count + 1,
        claimToken,
      };
    });
  }

  async finish(
    claim: Claim,
    outcome: ClaimOutcome,
    now: Date = new Date(),
  ): Promise<boolean> {
    validateOutcome(claim, outcome);
    return this.withTransaction(async (client) => {
      const isTerminal =
        outcome.kind !== "transient" || claim.attemptCount >= maxAttempts;
      const status =
        outcome.kind === "succeeded"
          ? "succeeded"
          : isTerminal
            ? "failed"
            : "pending";
      const nextAttemptAt =
        outcome.kind === "transient" && !isTerminal
          ? new Date(
              now.getTime() + retryDelayMilliseconds * claim.attemptCount,
            )
          : now;
      const result = await client.query<{ observation_id: string }>(
        `UPDATE stabilisation_work
         SET status = $4, claim_token = NULL, lease_expires_at = NULL,
             next_attempt_at = $5, failure_code = $6,
             output_path = $7, output_checksum = $8, output_length = $9,
             coverage = $10, diagnostics = $11, updated_at = $3
         WHERE work_id = $1 AND claim_token = $2 AND status = 'running'
           AND generation = $12 AND lease_expires_at > $3
         RETURNING observation_id`,
        [
          claim.workId,
          claim.claimToken,
          now,
          status,
          nextAttemptAt,
          outcome.kind === "succeeded" ? null : outcome.code,
          outcome.kind === "succeeded" ? outcome.path : null,
          outcome.kind === "succeeded" ? outcome.checksum : null,
          outcome.kind === "succeeded" ? outcome.length : null,
          outcome.kind === "succeeded" ? outcome.coverage : null,
          outcome.kind === "succeeded" ? outcome.diagnostics : null,
          claim.generation,
        ],
      );
      if (result.rowCount === 0) return false;
      if (isTerminal) {
        await this.workStore.publishIfSettled(client, claim.observationId);
      }
      return true;
    });
  }
}
