import type { Pool } from "pg";
import type { UploadQuota } from "../limits/upload_quota.js";
import { randomUUID } from "node:crypto";
import type { StabilisationMethod } from "../config.js";
import {
  StorageFailure,
  validId,
  parseManifest,
  type ImageFacts,
} from "../spots/manifest.js";
import { ReviewFiles } from "./review_files.js";
import type { ReviewStorage } from "./review_storage.js";
import { activeAlgorithmVersions } from "../stabilisation/work_store.js";
import type { ReviewOutcome } from "../stabilisation/work_store.js";
import { PhotoFiles } from "../spots/photo_files.js";
import type { PhotoStorage } from "../spots/photo_storage.js";
import type { SpotStorage } from "../spots/spot_storage.js";
import type { Receipt } from "../spots/spot_records.js";
import type { DerivedStorage } from "../stabilisation/derived_storage.js";
import { S3ReviewStorage } from "./s3_review_storage.js";

export interface ReviewMetadata {
  captureId: string;
  spotId: string;
  referenceObservationId?: string;
  image: ImageFacts;
}

interface ReviewRow {
  installation_id: string;
  capture_id: string | null;
  spot_id: string | null;
  reference_observation_id: string | null;
  image: ImageFacts | null;
  state: "staging" | "processing" | "ready" | "canceled" | "promoted";
  expires_at: Date;
  promoted_receipt: Receipt | null;
}

interface ReviewMethodRow {
  method: StabilisationMethod;
  status: "pending" | "running" | "succeeded" | "rejected" | "unavailable";
  algorithm_version: number | null;
  failure_code: string | null;
  output_checksum: string | null;
  output_length: number | null;
  output_path: string | null;
  coverage: number | null;
  diagnostics: Record<string, unknown> | null;
}

export class ReviewStore {
  private promotionTail: Promise<void> = Promise.resolve();
  constructor(
    private readonly pool: Pool,
    private readonly files: ReviewStorage,
    private readonly enabledMethods: readonly StabilisationMethod[] = [],
    private readonly derived?: DerivedStorage,
  ) {}

  async stage(
    id: string,
    installationId: string,
    metadata: ReviewMetadata,
    bytes: Buffer,
  ): Promise<{ state: string; methods: unknown[] }> {
    if (!validId(id))
      throw new StorageFailure(400, "Invalid review identifier");
    await this.pool.query(
      "INSERT INTO review_stages (review_id, installation_id, capture_id, spot_id, reference_observation_id, image, state, expires_at) VALUES ($1,$2,$3,$4,$5,$6,'staging',clock_timestamp()+interval '24 hours') ON CONFLICT DO NOTHING",
      [
        id,
        installationId,
        metadata.captureId,
        metadata.spotId,
        metadata.referenceObservationId ?? null,
        metadata.image,
      ],
    );
    const row = await this.row(id);
    if (
      !row ||
      row.installation_id !== installationId ||
      row.state === "canceled" ||
      row.state === "promoted"
    )
      throw new StorageFailure(409, "Review identifier is unavailable");
    if (
      row.capture_id !== metadata.captureId ||
      row.spot_id !== metadata.spotId ||
      row.reference_observation_id !==
        (metadata.referenceObservationId ?? null) ||
      row.image?.checksum !== metadata.image.checksum ||
      row.image.length !== metadata.image.length
    )
      throw new StorageFailure(
        409,
        "Review identifier belongs to another photograph",
      );
    await this.files.put(id, bytes, metadata.image);
    const after = await this.row(id);
    if (!after || after.state === "canceled" || after.state === "promoted") {
      await this.files.remove(id);
      throw new StorageFailure(409, "Review was canceled");
    }
    if (metadata.referenceObservationId) {
      for (const [position, method] of this.enabledMethods.entries()) {
        await this.pool.query(
          "INSERT INTO review_methods (review_id, method, position, status, algorithm_version) SELECT $1,$2,$3,'pending',$4 FROM review_stages WHERE review_id=$1 AND state NOT IN ('canceled','promoted') ON CONFLICT DO NOTHING",
          [id, method, position, activeAlgorithmVersions[method]],
        );
      }
    }
    await this.pool.query(
      "UPDATE review_stages SET state=$2 WHERE review_id=$1 AND state='staging'",
      [
        id,
        metadata.referenceObservationId && this.enabledMethods.length > 0
          ? "processing"
          : "ready",
      ],
    );
    return this.status(id, installationId);
  }

  private async row(id: string): Promise<ReviewRow | undefined> {
    return (
      await this.pool.query<ReviewRow>(
        "SELECT installation_id, capture_id, spot_id, reference_observation_id, image, state, expires_at, promoted_receipt FROM review_stages WHERE review_id=$1",
        [id],
      )
    ).rows[0];
  }

  async status(
    id: string,
    installationId: string,
  ): Promise<{ state: string; methods: unknown[] }> {
    if (!validId(id))
      throw new StorageFailure(400, "Invalid review identifier");
    const row = await this.row(id);
    if (
      !row ||
      row.installation_id !== installationId ||
      row.state === "canceled" ||
      row.state === "promoted" ||
      row.expires_at <= new Date()
    )
      throw new StorageFailure(404, "Review not found");
    const methods = (
      await this.pool.query<{
        method: string;
        status: string;
        failure_code: string | null;
      }>(
        "SELECT method, status, failure_code FROM review_methods WHERE review_id=$1 ORDER BY position",
        [id],
      )
    ).rows.map((method) => ({
      method: method.method,
      status:
        method.status === "pending" || method.status === "running"
          ? "processing"
          : method.status,
      ...(method.failure_code === null ? {} : { code: method.failure_code }),
    }));
    return { state: row.state, methods };
  }

  async promote(
    id: string,
    installationId: string,
    spotId: string,
    value: unknown,
    canCreateSpot: boolean,
    photos: PhotoStorage,
    storage: SpotStorage,
    isAdministrator = false,
    author: string | null = null,
  ): Promise<Receipt> {
    const previous = this.promotionTail;
    let release: () => void = () => {};
    this.promotionTail = new Promise<void>((resolve) => {
      release = resolve;
    });
    await previous;
    try {
      // Keep one promotion at a time: this operation temporarily uses a second
      // pooled connection while the staged row is locked for cancellation safety.
      return await this.promoteLocked(
        id,
        installationId,
        spotId,
        value,
        canCreateSpot,
        photos,
        storage,
        isAdministrator,
        author,
      );
    } finally {
      release();
    }
  }

  private async promoteLocked(
    id: string,
    installationId: string,
    spotId: string,
    value: unknown,
    canCreateSpot: boolean,
    photos: PhotoStorage,
    storage: SpotStorage,
    isAdministrator: boolean,
    author: string | null,
  ): Promise<Receipt> {
    if (!validId(id) || !validId(spotId))
      throw new StorageFailure(400, "Invalid review identifier");
    const client = await this.pool.connect();
    let receipt: Receipt;
    try {
      await client.query("BEGIN");
      const row = (
        await client.query<ReviewRow>(
          "SELECT installation_id, capture_id, spot_id, reference_observation_id, image, state, expires_at, promoted_receipt FROM review_stages WHERE review_id=$1 FOR UPDATE",
          [id],
        )
      ).rows[0];
      if (
        !row ||
        row.installation_id !== installationId ||
        row.state === "canceled" ||
        row.expires_at <= new Date()
      )
        throw new StorageFailure(404, "Review not found");
      const repeat = row.reference_observation_id !== null;
      if (!repeat && !canCreateSpot)
        throw new StorageFailure(
          403,
          "Only administrators may create spots for this project",
        );
      const manifest = parseManifest(value, { repeat });
      if (
        row.spot_id !== spotId ||
        manifest.observationId !== row.capture_id ||
        manifest.referenceObservationId !==
          (row.reference_observation_id ?? undefined) ||
        manifest.image.checksum !== row.image?.checksum ||
        manifest.image.length !== row.image.length ||
        manifest.image.mediaType !== row.image.mediaType
      )
        throw new StorageFailure(409, "Review does not match this capture");
      if (row.state === "promoted") {
        if (!row.promoted_receipt)
          throw new StorageFailure(503, "Promotion receipt requires attention");
        receipt = row.promoted_receipt;
      } else {
        const methods = (
          await client.query<ReviewMethodRow>(
            "SELECT method, status, algorithm_version, failure_code, output_checksum, output_length, output_path, coverage, diagnostics FROM review_methods WHERE review_id=$1 ORDER BY position FOR UPDATE",
            [id],
          )
        ).rows;
        const outcomes: ReviewOutcome[] = [];
        for (const method of methods) {
          let outputPath: string | null = null;
          if (
            this.enabledMethods.includes(method.method) &&
            method.status === "succeeded" &&
            method.algorithm_version ===
              activeAlgorithmVersions[method.method] &&
            method.output_checksum &&
            method.output_length &&
            method.coverage !== null &&
            method.diagnostics
          ) {
            if (
              photos instanceof PhotoFiles &&
              this.files instanceof ReviewFiles
            ) {
              outputPath = await photos.linkReviewResult(
                id,
                spotId,
                manifest.observationId,
                method.method,
                method.algorithm_version,
                this.files.resultPath(id, method.method),
                method.output_checksum,
                method.output_length,
              );
            } else if (
              this.files instanceof S3ReviewStorage &&
              this.derived &&
              method.output_path
            ) {
              outputPath = `stabilised/${spotId}/${manifest.observationId}/${method.method}/${method.algorithm_version}/1/${randomUUID()}.png`;
              const result = await this.files.verifiedResult(
                method.output_path,
                method.output_checksum,
                method.output_length,
              );
              await this.derived.put(
                outputPath,
                result,
                method.output_checksum,
              );
            } else {
              throw new StorageFailure(
                503,
                "Stabilisation storage requires attention",
              );
            }
          }
          outcomes.push({
            method: method.method,
            algorithmVersion: method.algorithm_version,
            status:
              method.status === "pending" || method.status === "running"
                ? "processing"
                : method.status,
            failureCode: method.failure_code,
            outputPath,
            outputChecksum: outputPath ? method.output_checksum : null,
            outputLength: outputPath ? method.output_length : null,
            coverage: outputPath ? method.coverage : null,
            diagnostics: outputPath ? method.diagnostics : null,
          });
        }
        receipt = await storage.promoteReview(
          spotId,
          manifest,
          id,
          await this.files.verified(id, manifest.image),
          repeat,
          outcomes,
          isAdministrator,
          author,
        );
        await client.query(
          "UPDATE review_stages SET state='promoted', promoted_receipt=$2, expires_at=clock_timestamp()+interval '24 hours' WHERE review_id=$1",
          [id, receipt],
        );
        await client.query(
          "UPDATE upload_reservations SET review_id=NULL WHERE review_id=$1 AND capture_id=$2",
          [id, row.capture_id],
        );
      }
      await client.query("COMMIT");
    } catch (error) {
      await client.query("ROLLBACK");
      throw error;
    } finally {
      client.release();
    }
    try {
      await this.files.remove(id);
    } catch {
      // The acknowledged receipt is durable; periodic staging cleanup retries.
    }
    return receipt;
  }

  async cancel(
    id: string,
    installationId: string,
    quota?: UploadQuota,
  ): Promise<void> {
    if (!validId(id))
      throw new StorageFailure(400, "Invalid review identifier");
    const client = await this.pool.connect();
    try {
      await client.query("BEGIN");
      if (quota) await client.query("SELECT pg_advisory_xact_lock(1947202612)");
      const result = await client.query<{ capture_id: string | null }>(
        "INSERT INTO review_stages (review_id, installation_id, state, expires_at) VALUES ($1,$2,'canceled',clock_timestamp()+interval '24 hours') ON CONFLICT (review_id) DO UPDATE SET state='canceled' WHERE review_stages.installation_id=EXCLUDED.installation_id AND review_stages.state!='promoted' RETURNING capture_id",
        [id, installationId],
      );
      if (result.rowCount !== 1) {
        const row = await client.query<{
          installation_id: string;
          state: string;
        }>(
          "SELECT installation_id, state FROM review_stages WHERE review_id=$1",
          [id],
        );
        if (row.rows[0]?.installation_id !== installationId) {
          throw new StorageFailure(
            409,
            "Review identifier belongs to another installation",
          );
        }
        if (row.rows[0]?.state !== "promoted") {
          throw new StorageFailure(409, "Review identifier is unavailable");
        }
      } else {
        await client.query("DELETE FROM review_methods WHERE review_id=$1", [
          id,
        ]);
        const captureId = result.rows[0]?.capture_id;
        if (captureId && quota) {
          await quota.releaseReviewInTransaction(client, id, captureId);
        }
      }
      await client.query("COMMIT");
    } catch (error) {
      await client.query("ROLLBACK");
      throw error;
    } finally {
      client.release();
    }
    await this.files.remove(id);
  }
}
