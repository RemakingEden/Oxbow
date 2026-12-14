import { randomUUID } from "node:crypto";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { Pool } from "pg";
import type { StabilisationMethod } from "../config.js";
import type { ImageFacts } from "../spots/manifest.js";
import type { PhotoStorage } from "../spots/photo_storage.js";
import { verifyGeneratedPng } from "../stabilisation/derived_files.js";
import type { ReviewProcessor } from "./review_worker.js";
import { S3ReviewStorage } from "./s3_review_storage.js";

interface ClaimedMethod {
  review_id: string;
  method: StabilisationMethod;
  claim_token: string;
}

export class S3ReviewWorker {
  constructor(
    private readonly pool: Pool,
    private readonly photos: PhotoStorage,
    private readonly reviews: S3ReviewStorage,
    private readonly processor: ReviewProcessor,
  ) {}

  async processNext(): Promise<boolean> {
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
       RETURNING method.review_id, method.method, method.claim_token`,
        [randomUUID()],
      )
    ).rows[0];
    if (!claim) return false;
    const directory = await mkdtemp(join(tmpdir(), "arta-review-"));
    const referencePath = join(directory, "reference.jpg");
    const sourcePath = join(directory, "source.jpg");
    const outputPath = join(directory, "output.png");
    let status: "succeeded" | "rejected" | "unavailable" = "unavailable";
    let code: string | null = "processor_error";
    let outputKey: string | null = null;
    let checksum: string | null = null;
    let length: number | null = null;
    let coverage: number | null = null;
    let diagnostics: Record<string, unknown> | null = null;
    try {
      const source = (
        await this.pool.query<{
          reference_observation_id: string;
          image: ImageFacts;
        }>(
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
        await writeFile(
          sourcePath,
          await this.reviews.verified(claim.review_id, source.image),
        );
        await writeFile(
          referencePath,
          await this.photos.original(
            source.reference_observation_id,
            reference.metadata.image,
          ),
        );
        const result = await this.processor(
          referencePath,
          sourcePath,
          claim.method,
          outputPath,
        );
        status = result.status;
        code = result.status === "rejected" ? result.code : null;
        if (result.status === "succeeded") {
          const verified = await verifyGeneratedPng(outputPath);
          outputKey = await this.reviews.putResult(
            claim.review_id,
            claim.method,
            claim.claim_token,
            await readFile(outputPath),
            verified.checksum,
          );
          checksum = verified.checksum;
          length = verified.length;
          coverage = result.coverage;
          diagnostics = result.diagnostics;
        }
      }
    } catch {
      status = "unavailable";
      code = "processor_error";
    } finally {
      await rm(directory, { recursive: true, force: true });
    }
    const recorded = await this.pool.query(
      `UPDATE review_methods AS method SET status=$4, failure_code=$5, lease_expires_at=NULL, claim_token=NULL,
         output_checksum=$6, output_length=$7, coverage=$8, diagnostics=$9, output_path=$10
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
        outputKey,
      ],
    );
    if ((recorded.rowCount === 0 || status !== "succeeded") && outputKey) {
      await this.reviews.removeResult(outputKey);
    }
    await this.pool.query(
      `UPDATE review_stages AS stage SET state='ready' WHERE stage.review_id=$1 AND stage.state='processing'
         AND NOT EXISTS (SELECT 1 FROM review_methods AS method WHERE method.review_id=stage.review_id AND method.status IN ('pending','running'))`,
      [claim.review_id],
    );
    return true;
  }
}
