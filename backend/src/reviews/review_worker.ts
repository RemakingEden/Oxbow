import { randomUUID } from "node:crypto";
import { rename, unlink } from "node:fs/promises";
import type { Pool } from "pg";
import type { StabilisationMethod } from "../config.js";
import type { PhotoFiles } from "../spots/photo_files.js";
import type { ProcessorResult } from "../stabilisation/processor_result.js";
import type { ReviewFiles } from "./review_files.js";
import type { ImageFacts } from "../spots/manifest.js";
import { verifyGeneratedPng } from "../stabilisation/derived_files.js";
import { workerErrorDetails } from "../stabilisation/worker_diagnostics.js";

interface ClaimedMethod {
  review_id: string;
  method: StabilisationMethod;
  claim_token: string;
  algorithm_version: number | null;
}

interface ReviewSource {
  reference_observation_id: string;
  image: ImageFacts;
}

export type ReviewProcessor = (
  referencePath: string,
  sourcePath: string,
  method: StabilisationMethod,
  outputPath: string,
) => Promise<ProcessorResult>;

export class ReviewWorker {
  constructor(
    private readonly pool: Pool,
    private readonly photos: PhotoFiles,
    private readonly reviews: ReviewFiles,
    private readonly processor: ReviewProcessor,
  ) {}

  async processNext(): Promise<boolean> {
    const token = randomUUID();
    const claim = (
      await this.pool.query<ClaimedMethod>(
        `WITH candidate AS (
         SELECT method.review_id, method.method
         FROM review_methods AS method
         JOIN review_stages AS stage ON stage.review_id=method.review_id
         WHERE stage.state='processing' AND stage.expires_at>clock_timestamp()
           AND (method.status='pending' OR (method.status='running' AND method.lease_expires_at<clock_timestamp()))
         ORDER BY stage.created_at, method.position
         FOR UPDATE OF method SKIP LOCKED LIMIT 1
       )
       UPDATE review_methods AS method
       SET status='running', lease_expires_at=clock_timestamp()+interval '3 minutes', claim_token=$1
       FROM candidate WHERE method.review_id=candidate.review_id AND method.method=candidate.method
       RETURNING method.review_id, method.method, method.claim_token, method.algorithm_version`,
        [token],
      )
    ).rows[0];
    if (!claim) return false;
    console.log(
      JSON.stringify({
        event: "stabilisation_review_started",
        method: claim.method,
      }),
    );
    const outputPath = `${this.reviews.path(claim.review_id)}.${claim.method}.${token}.png`;
    let status: "succeeded" | "rejected" | "unavailable" = "unavailable";
    let code: string | null = "processor_error";
    let checksum: string | null = null;
    let length: number | null = null;
    let coverage: number | null = null;
    let diagnostics: Record<string, unknown> | null = null;
    const resultPath = this.reviews.resultPath(claim.review_id, claim.method);
    try {
      const source = (
        await this.pool.query<ReviewSource>(
          "SELECT reference_observation_id, image FROM review_stages WHERE review_id=$1 AND state='processing'",
          [claim.review_id],
        )
      ).rows[0];
      const reference = source
        ? (
            await this.pool.query<{ metadata: { image: ImageFacts } }>(
              "SELECT metadata FROM observations WHERE observation_id=$1 AND state='complete'",
              [source.reference_observation_id],
            )
          ).rows[0]
        : undefined;
      if (!source || !reference) {
        code = "reference_unavailable";
      } else {
        await this.reviews.verified(claim.review_id, source.image);
        await this.photos.original(
          source.reference_observation_id,
          reference.metadata.image,
        );
        const result = await this.processor(
          this.photos.originalPath(source.reference_observation_id),
          this.reviews.path(claim.review_id),
          claim.method,
          outputPath,
        );
        status = result.status;
        code = result.status === "rejected" ? result.code : null;
        if (result.status === "succeeded") {
          const verified = await verifyGeneratedPng(outputPath);
          await rename(outputPath, resultPath);
          await this.reviews.sync();
          checksum = verified.checksum;
          length = verified.length;
          coverage = result.coverage;
          diagnostics = result.diagnostics;
        }
      }
    } catch (error) {
      status = "unavailable";
      code = "processor_error";
      console.error(
        JSON.stringify({
          event: "stabilisation_review_attempt_failed",
          method: claim.method,
          error: workerErrorDetails(error),
        }),
      );
    }
    try {
      await unlink(outputPath);
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== "ENOENT") throw error;
    }
    const recorded = await this.pool.query(
      `UPDATE review_methods AS method SET status=$4, failure_code=$5, lease_expires_at=NULL, claim_token=NULL,
         output_checksum=$6, output_length=$7, coverage=$8, diagnostics=$9
       WHERE method.review_id=$1 AND method.method=$2 AND method.claim_token=$3
         AND EXISTS (SELECT 1 FROM review_stages AS stage WHERE stage.review_id=method.review_id AND stage.state='processing' AND stage.expires_at>clock_timestamp())`,
      [
        claim.review_id,
        claim.method,
        claim.claim_token,
        status,
        code,
        checksum,
        length,
        coverage,
        diagnostics,
      ],
    );
    if (recorded.rowCount === 0 || status !== "succeeded") {
      try {
        await unlink(resultPath);
      } catch (error) {
        if ((error as NodeJS.ErrnoException).code !== "ENOENT") throw error;
      }
    }
    await this.pool.query(
      `UPDATE review_stages AS stage SET state='ready' WHERE stage.review_id=$1 AND stage.state='processing'
         AND NOT EXISTS (SELECT 1 FROM review_methods AS method WHERE method.review_id=stage.review_id AND method.status IN ('pending','running'))`,
      [claim.review_id],
    );
    console.log(
      JSON.stringify({
        event: "stabilisation_review_finished",
        method: claim.method,
        status,
        code,
      }),
    );
    return true;
  }
}
