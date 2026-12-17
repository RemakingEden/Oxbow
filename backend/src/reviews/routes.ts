import { contributor, ContributorFailure } from "../moderation/contributor.js";
import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import type { Pool } from "pg";
import type { Config } from "../config.js";
import { UploadQuota, UploadQuotaExceeded } from "../limits/upload_quota.js";
import { PublicationCooldownExceeded } from "../limits/publication_cooldown.js";
import { resolveAccess, requireProjectAccess } from "../access/access.js";
import { maxImageBytes } from "../spots/contract_limits.js";
import {
  StorageFailure,
  validId,
  verifyBytes,
  type ImageFacts,
} from "../spots/manifest.js";
import type { ReviewStorage } from "./review_storage.js";
import type { DerivedStorage } from "../stabilisation/derived_storage.js";
import { ReviewStore, type ReviewMetadata } from "./review_store.js";
import type { PhotoStorage } from "../spots/photo_storage.js";
import { SpotStorage } from "../spots/spot_storage.js";
import { enforceUploadImage } from "../spots/upload_image_policy.js";
import {
  PhotoFlagged,
  type PhotoModeration,
} from "../moderation/photo_moderation.js";

function parseMetadata(value: unknown): ReviewMetadata {
  if (!value || typeof value !== "object" || Array.isArray(value))
    throw new StorageFailure(400, "Invalid review metadata");
  const data = value as Record<string, unknown>;
  if (
    Object.keys(data).some(
      (key) =>
        !["captureId", "spotId", "referenceObservationId", "image"].includes(
          key,
        ),
    ) ||
    typeof data.captureId !== "string" ||
    !validId(data.captureId) ||
    typeof data.spotId !== "string" ||
    !validId(data.spotId) ||
    (data.referenceObservationId !== undefined &&
      (typeof data.referenceObservationId !== "string" ||
        !validId(data.referenceObservationId))) ||
    !data.image ||
    typeof data.image !== "object" ||
    Array.isArray(data.image)
  )
    throw new StorageFailure(400, "Invalid review metadata");
  const image = data.image as Record<string, unknown>;
  if (
    Object.keys(image).length !== 3 ||
    typeof image.checksum !== "string" ||
    !/^[a-f0-9]{64}$/.test(image.checksum) ||
    typeof image.length !== "number" ||
    !Number.isInteger(image.length) ||
    image.length < 4 ||
    image.length > maxImageBytes ||
    image.mediaType !== "image/jpeg"
  )
    throw new StorageFailure(400, "Invalid review image facts");
  return {
    captureId: data.captureId,
    spotId: data.spotId,
    ...(data.referenceObservationId === undefined
      ? {}
      : { referenceObservationId: data.referenceObservationId as string }),
    image: image as unknown as ImageFacts,
  };
}

async function readStage(
  request: FastifyRequest,
  onMetadata?: (metadata: ReviewMetadata) => Promise<void>,
): Promise<{ metadata: ReviewMetadata; bytes: Buffer }> {
  if (!request.isMultipart())
    throw new StorageFailure(415, "Use multipart/form-data");
  let metadata: ReviewMetadata | undefined;
  let bytes: Buffer | undefined;
  for await (const part of request.parts()) {
    if (part.type === "field") {
      if (
        part.fieldname !== "metadata" ||
        metadata ||
        bytes ||
        part.valueTruncated
      )
        throw new StorageFailure(400, "Send metadata before one image");
      let parsed: unknown = part.value;
      if (typeof parsed === "string") {
        try {
          parsed = JSON.parse(parsed) as unknown;
        } catch {
          throw new StorageFailure(400, "Invalid review metadata");
        }
      }
      metadata = parseMetadata(parsed);
      await onMetadata?.(metadata);
    } else {
      if (
        !metadata ||
        bytes ||
        part.fieldname !== "image" ||
        part.mimetype !== "image/jpeg"
      ) {
        part.file.resume();
        throw new StorageFailure(400, "Send metadata before one JPEG image");
      }
      bytes = await part.toBuffer();
    }
  }
  if (!metadata || !bytes)
    throw new StorageFailure(400, "Send metadata before one image");
  verifyBytes(bytes, metadata.image);
  return { metadata, bytes };
}

function failure(reply: FastifyReply, error: unknown) {
  if (error instanceof ContributorFailure)
    return reply
      .code(error.statusCode)
      .send({ code: error.code, error: error.message });
  if (error instanceof PhotoFlagged)
    return reply
      .code(422)
      .send({ code: "photo_flagged", error: error.message });
  if (error instanceof PublicationCooldownExceeded)
    return reply
      .header("Retry-After", error.retryAfterSeconds)
      .code(429)
      .send({ code: "spot_cooldown", error: error.message });
  if (error instanceof UploadQuotaExceeded)
    return reply
      .header("Retry-After", error.retryAfterSeconds)
      .code(429)
      .send({ error: error.message });
  if (error instanceof StorageFailure)
    return reply.code(error.statusCode).send({ error: error.message });
  if (
    error &&
    typeof error === "object" &&
    "code" in error &&
    error.code === "FST_REQ_FILE_TOO_LARGE"
  )
    return reply
      .code(413)
      .send({ error: "Photograph exceeds the upload size limit" });
  return reply
    .code(503)
    .send({ error: "Review storage temporarily unavailable" });
}

export function registerReviewRoutes(
  app: FastifyInstance,
  pool: Pool,
  config: Config,
  photos: PhotoStorage,
  reviews: ReviewStorage,
  derived?: DerivedStorage,
  moderation?: PhotoModeration,
): void {
  const store = new ReviewStore(
    pool,
    reviews,
    config.stabilisation.enabled ? config.stabilisation.methods : [],
    derived,
  );
  const storage = new SpotStorage(
    pool,
    photos,
    config.stabilisation,
    config.spotMinPublicationIntervalSeconds,
  );
  const quota = new UploadQuota(config.uploadLimits);
  app.put<{ Params: { uuid: string } }>(
    "/api/v1/staged-photos/:uuid",
    { onRequest: requireProjectAccess(pool, config) },
    async (request, reply) => {
      try {
        const access = await resolveAccess(request, reply, pool, config);
        if (!access) return reply;
        await contributor(request, pool);
        const { metadata, bytes } = await readStage(request, async (value) => {
          if (!validId(request.params.uuid))
            throw new StorageFailure(400, "Invalid review identifier");
          const completed = await pool.query(
            "SELECT 1 FROM observations WHERE observation_id=$1 AND state='complete'",
            [value.captureId],
          );
          if (!completed.rowCount && !access.isAdministrator)
            await quota.preflight(pool, {
              captureId: value.captureId,
              spotId: value.spotId,
              checksum: value.image.checksum,
              imageBytes: value.image.length,
              reviewId: request.params.uuid,
            });
        });
        await enforceUploadImage(bytes, config);
        const spotClient = await pool.connect();
        let discardClient = false;
        try {
          await spotClient.query(
            "SELECT pg_advisory_lock(hashtextextended($1, 0))",
            [`spot:${metadata.spotId}`],
          );
          const parent = await pool.query<{ removal_state: string }>(
            "SELECT removal_state FROM spot_baselines WHERE spot_id=$1",
            [metadata.spotId],
          );
          if (
            parent.rows[0]?.removal_state !== undefined &&
            parent.rows[0].removal_state !== "active"
          )
            throw new StorageFailure(410, "Spot is being removed");
          if (
            !parent.rowCount &&
            (
              await pool.query("SELECT 1 FROM purged_spots WHERE spot_id=$1", [
                metadata.spotId,
              ])
            ).rowCount
          )
            throw new StorageFailure(410, "Spot has been permanently removed");
          if (metadata.referenceObservationId) {
            const reference = await pool.query(
              "SELECT 1 FROM observations WHERE observation_id=$1 AND spot_id=$2 AND state='complete'",
              [metadata.referenceObservationId, metadata.spotId],
            );
            if (reference.rowCount !== 1)
              throw new StorageFailure(404, "Reference photograph not found");
          }
          if (!access.isAdministrator && moderation)
            await moderation.check(bytes);
          if (!access.isAdministrator)
            await quota.reserve(pool, {
              captureId: metadata.captureId,
              spotId: metadata.spotId,
              checksum: metadata.image.checksum,
              imageBytes: metadata.image.length,
              reviewId: request.params.uuid,
            });
          return await store.stage(
            request.params.uuid,
            access.installationId,
            metadata,
            bytes,
          );
        } finally {
          try {
            await spotClient.query("SELECT pg_advisory_unlock_all()");
          } catch {
            discardClient = true;
            console.error(
              "Review stage spot unlock failed; database client discarded",
            );
          }
          spotClient.release(discardClient);
        }
      } catch (error) {
        return failure(reply, error);
      }
    },
  );
  app.get<{ Params: { uuid: string } }>(
    "/api/v1/staged-photos/:uuid/status",
    { onRequest: requireProjectAccess(pool, config) },
    async (request, reply) => {
      try {
        return await store.status(
          request.params.uuid,
          request.headers["x-rewilding-installation"] as string,
        );
      } catch (error) {
        return failure(reply, error);
      }
    },
  );
  app.post<{ Params: { uuid: string }; Body: unknown }>(
    "/api/v1/staged-photos/:uuid/confirm",
    { onRequest: requireProjectAccess(pool, config) },
    async (request, reply) => {
      try {
        const body = request.body;
        if (
          !body ||
          typeof body !== "object" ||
          Array.isArray(body) ||
          Object.keys(body).length !== 2 ||
          !("spotId" in body) ||
          !("metadata" in body) ||
          typeof body.spotId !== "string"
        )
          throw new StorageFailure(400, "Invalid review confirmation");
        const access = await resolveAccess(request, reply, pool, config);
        if (!access) return reply;
        const author = await contributor(request, pool);
        if (
          !access.isAdministrator &&
          moderation &&
          validId(request.params.uuid)
        ) {
          const staged = await pool.query<{
            image: ImageFacts;
            state: string;
          }>(
            "SELECT image, state FROM review_stages WHERE review_id=$1 AND installation_id=$2",
            [request.params.uuid, access.installationId],
          );
          const row = staged.rows[0];
          if (
            row &&
            row.state !== "promoted" &&
            row.state !== "canceled" &&
            row.image
          ) {
            const bytes = await reviews.verified(
              request.params.uuid,
              row.image,
            );
            try {
              await moderation.check(bytes);
            } catch (error) {
              if (error instanceof PhotoFlagged) {
                await store.cancel(
                  request.params.uuid,
                  access.installationId,
                  quota,
                );
              }
              throw error;
            }
          }
        }
        return await store.promote(
          request.params.uuid,
          access.installationId,
          body.spotId,
          body.metadata,
          access.canCreateSpots,
          photos,
          storage,
          access.isAdministrator,
          author,
        );
      } catch (error) {
        return failure(reply, error);
      }
    },
  );
  app.delete<{ Params: { uuid: string } }>(
    "/api/v1/staged-photos/:uuid",
    { onRequest: requireProjectAccess(pool, config) },
    async (request, reply) => {
      try {
        await store.cancel(
          request.params.uuid,
          request.headers["x-rewilding-installation"] as string,
          quota,
        );
        return reply.code(204).send();
      } catch (error) {
        return failure(reply, error);
      }
    },
  );
}
