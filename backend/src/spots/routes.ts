import { contributor, ContributorFailure } from "../moderation/contributor.js";
import multipart from "@fastify/multipart";
import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import type { Pool } from "pg";
import type { Config } from "../config.js";
import { UploadQuota, UploadQuotaExceeded } from "../limits/upload_quota.js";
import { PublicationCooldownExceeded } from "../limits/publication_cooldown.js";
import {
  requireSpotCreation,
  requireProjectAccess,
  requireAdministrator,
  resolveAccess,
} from "../access/access.js";
import type { PhotoStorage } from "./photo_storage.js";
import { DisplayImages } from "./display_images.js";
import { SpotStorage } from "./spot_storage.js";
import { enforceUploadImage } from "./upload_image_policy.js";
import { SpotRemoval } from "./spot_removal.js";
import { ObservationRemoval } from "./observation_removal.js";
import type { DerivedStorage } from "../stabilisation/derived_storage.js";
import {
  PhotoFlagged,
  type PhotoModeration,
} from "../moderation/photo_moderation.js";
import {
  maxFeedPageItems,
  maxImageBytes,
  maxMetadataBytes,
} from "./contract_limits.js";
import {
  StorageFailure,
  parseManifest,
  validId,
  verifyBytes,
  type Manifest,
} from "./manifest.js";

function fastifyErrorCode(error: unknown): string | undefined {
  if (error === null || typeof error !== "object" || !("code" in error))
    return undefined;
  return typeof error.code === "string" ? error.code : undefined;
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
  const code = fastifyErrorCode(error);
  if (code === "FST_REQ_FILE_TOO_LARGE")
    return reply
      .code(413)
      .send({ error: "Photograph exceeds the upload size limit" });
  if (code?.startsWith("FST_"))
    return reply.code(400).send({ error: "Invalid multipart capture request" });
  return reply.code(503).send({
    error:
      "Photograph storage temporarily unavailable. Retry with the same identifiers.",
  });
}
async function readCapture(
  request: FastifyRequest,
  repeat = false,
  onMetadata?: (metadata: Manifest) => Promise<void>,
) {
  if (!request.isMultipart())
    throw new StorageFailure(415, "Use multipart/form-data");
  let metadata: Manifest | undefined;
  let bytes: Buffer | undefined;
  try {
    for await (const part of request.parts()) {
      if (part.type === "field") {
        if (
          part.fieldname !== "metadata" ||
          metadata ||
          bytes ||
          part.valueTruncated ||
          part.fieldnameTruncated
        )
          throw new StorageFailure(
            400,
            "Send metadata before exactly one image",
          );
        let metadataValue: unknown = part.value;
        if (typeof metadataValue === "string") {
          try {
            metadataValue = JSON.parse(metadataValue);
          } catch {
            throw new StorageFailure(400, "Invalid multipart capture request");
          }
        }
        metadata = parseManifest(metadataValue, { repeat });
        await onMetadata?.(metadata);
      } else {
        if (!metadata || bytes || part.fieldname !== "image") {
          part.file.resume();
          throw new StorageFailure(
            400,
            "Send metadata before exactly one image",
          );
        }
        if (part.mimetype !== "image/jpeg") {
          part.file.resume();
          throw new StorageFailure(415, "Only image/jpeg is supported");
        }
        bytes = await part.toBuffer();
      }
    }
  } catch (error) {
    if (fastifyErrorCode(error) === "ERR_STREAM_PREMATURE_CLOSE")
      throw new StorageFailure(400, "Invalid multipart capture request");
    throw error;
  }
  if (!metadata || !bytes)
    throw new StorageFailure(400, "Send metadata before exactly one image");
  return { metadata, bytes };
}
export function registerSpots(
  app: FastifyInstance,
  pool: Pool,
  config: Config,
  files: PhotoStorage,
  moderation?: PhotoModeration,
  derived?: DerivedStorage,
): void {
  app.register(multipart, {
    limits: {
      files: 1,
      fields: 1,
      parts: 2,
      fileSize: config.uploadImageMaxBytes ?? maxImageBytes,
      fieldSize: maxMetadataBytes,
      fieldNameSize: 100,
      headerPairs: 50,
    },
  });
  const storage = new SpotStorage(
    pool,
    files,
    config.stabilisation,
    config.spotMinPublicationIntervalSeconds,
  );
  const displays = new DisplayImages(config.displayImage);
  const quota = new UploadQuota(config.uploadLimits);
  const removal = new SpotRemoval(pool, config.spotRemovalDays);
  const observationRemoval = derived
    ? new ObservationRemoval(pool, files, derived)
    : undefined;
  async function reserve(
    spotId: string,
    metadata: Manifest,
    observationId?: string,
    persist = false,
    isAdministrator = false,
  ) {
    if (
      !validId(spotId) ||
      (observationId !== undefined && observationId !== metadata.observationId)
    )
      throw new StorageFailure(400, "Invalid capture identifier");
    const completed = await pool.query(
      "SELECT 1 FROM observations WHERE observation_id=$1 AND state='complete'",
      [metadata.observationId],
    );
    if (completed.rowCount) return;
    if (isAdministrator) return;
    const request = {
      captureId: metadata.observationId,
      spotId,
      checksum: metadata.image.checksum,
      imageBytes: metadata.image.length,
    };
    if (persist) await quota.reserve(pool, request);
    else await quota.preflight(pool, request);
  }
  app.get<{ Params: { spotId: string } }>(
    "/api/v1/spots/:spotId/description",
    { onRequest: requireProjectAccess(pool, config) },
    async (request, reply) => {
      try {
        const access = await resolveAccess(request, reply, pool, config);
        if (!access) return reply;
        return await storage.description(
          request.params.spotId,
          access.isAdministrator,
        );
      } catch (error) {
        return failure(reply, error);
      }
    },
  );
  app.put<{ Params: { spotId: string }; Body: unknown }>(
    "/api/v1/spots/:spotId/description",
    { onRequest: requireAdministrator(pool, config), bodyLimit: 8192 },
    async (request, reply) => {
      const body = request.body;
      if (!body || typeof body !== "object" || Array.isArray(body))
        return reply.code(400).send({ error: "Invalid spot description" });
      const fields = body as Record<string, unknown>;
      if (
        Object.keys(fields).length !== 2 ||
        typeof fields.descriptionMarkdown !== "string" ||
        typeof fields.expectedRevision !== "number"
      )
        return reply.code(400).send({ error: "Invalid spot description" });
      try {
        return await storage.updateDescription(
          request.params.spotId,
          fields.descriptionMarkdown,
          fields.expectedRevision,
        );
      } catch (error) {
        return failure(reply, error);
      }
    },
  );
  app.put<{ Params: { spotId: string } }>(
    "/api/v1/spots/:spotId",
    { onRequest: requireSpotCreation(pool, config) },
    async (request, reply) => {
      try {
        const access = await resolveAccess(request, reply, pool, config);
        if (!access) return reply;
        const author = await contributor(request, pool);
        const { metadata, bytes } = await readCapture(request, false, (value) =>
          reserve(
            request.params.spotId,
            value,
            undefined,
            false,
            access.isAdministrator,
          ),
        );
        verifyBytes(bytes, metadata.image);
        await enforceUploadImage(bytes, config);
        if (!access.isAdministrator && moderation) {
          const complete = await pool.query(
            "SELECT 1 FROM observations WHERE observation_id=$1 AND state='complete'",
            [metadata.observationId],
          );
          if (!complete.rowCount) await moderation.check(bytes);
        }
        return await storage.save(
          request.params.spotId,
          metadata,
          bytes,
          () =>
            reserve(
              request.params.spotId,
              metadata,
              undefined,
              true,
              access.isAdministrator,
            ),
          author,
        );
      } catch (error) {
        return failure(reply, error);
      }
    },
  );
  app.put<{ Params: { spotId: string; observationId: string } }>(
    "/api/v1/spots/:spotId/observations/:observationId",
    { onRequest: requireProjectAccess(pool, config) },
    async (request, reply) => {
      try {
        const access = await resolveAccess(request, reply, pool, config);
        if (!access) return reply;
        const author = await contributor(request, pool);
        const { metadata, bytes } = await readCapture(request, true, (value) =>
          reserve(
            request.params.spotId,
            value,
            request.params.observationId,
            false,
            access.isAdministrator,
          ),
        );
        verifyBytes(bytes, metadata.image);
        await enforceUploadImage(bytes, config);
        if (!access.isAdministrator && moderation) {
          const complete = await pool.query(
            "SELECT 1 FROM observations WHERE observation_id=$1 AND state='complete'",
            [metadata.observationId],
          );
          if (!complete.rowCount) await moderation.check(bytes);
        }
        return await storage.saveRepeat(
          request.params.spotId,
          request.params.observationId,
          metadata,
          bytes,
          access.isAdministrator,
          () =>
            reserve(
              request.params.spotId,
              metadata,
              request.params.observationId,
              true,
              access.isAdministrator,
            ),
          author,
        );
      } catch (error) {
        return failure(reply, error);
      }
    },
  );
  app.get<{ Querystring: { after?: string; limit?: string } }>(
    "/api/v1/spots",
    { onRequest: requireProjectAccess(pool, config) },
    async (request, reply) => {
      try {
        const { after, limit } = request.query;
        if (
          Object.keys(request.query).some(
            (key) => !["after", "limit"].includes(key),
          ) ||
          (after !== undefined && typeof after !== "string") ||
          (limit !== undefined &&
            (typeof limit !== "string" || !/^[1-9]\d*$/.test(limit)))
        ) {
          throw new StorageFailure(400, "Invalid spot list query");
        }
        return await storage.list(
          after,
          limit === undefined ? maxFeedPageItems : Number(limit),
        );
      } catch (error) {
        if (error instanceof StorageFailure)
          return reply.code(error.statusCode).send({ error: error.message });
        return reply
          .code(503)
          .send({ error: "Project temporarily unavailable" });
      }
    },
  );
  app.get<{ Querystring: { after?: string; limit?: string } }>(
    "/api/v1/admin/removed-spots",
    { onRequest: requireAdministrator(pool, config) },
    async (request, reply) => {
      try {
        const { after, limit } = request.query;
        if (
          Object.keys(request.query).some(
            (key) => !["after", "limit"].includes(key),
          ) ||
          (after !== undefined && typeof after !== "string") ||
          (limit !== undefined &&
            (typeof limit !== "string" || !/^[1-9]\d*$/.test(limit)))
        )
          throw new StorageFailure(400, "Invalid removed spot list query");
        return await removal.list(
          after,
          limit === undefined ? maxFeedPageItems : Number(limit),
        );
      } catch (error) {
        return failure(reply, error);
      }
    },
  );
  app.post<{ Params: { spotId: string } }>(
    "/api/v1/admin/spots/:spotId/remove",
    { onRequest: requireAdministrator(pool, config) },
    async (request, reply) => {
      try {
        return await removal.mark(request.params.spotId);
      } catch (error) {
        return failure(reply, error);
      }
    },
  );
  app.post<{ Params: { spotId: string } }>(
    "/api/v1/admin/spots/:spotId/restore",
    { onRequest: requireAdministrator(pool, config) },
    async (request, reply) => {
      try {
        return await removal.restore(request.params.spotId);
      } catch (error) {
        return failure(reply, error);
      }
    },
  );
  app.post<{ Params: { spotId: string } }>(
    "/api/v1/admin/spots/:spotId/purge",
    { onRequest: requireAdministrator(pool, config) },
    async (request, reply) => {
      try {
        return await removal.requestPurge(request.params.spotId);
      } catch (error) {
        return failure(reply, error);
      }
    },
  );
  if (observationRemoval)
    app.delete<{
      Params: { spotId: string; observationId: string };
    }>(
      "/api/v1/admin/spots/:spotId/observations/:observationId",
      { onRequest: requireAdministrator(pool, config) },
      async (request, reply) => {
        try {
          await observationRemoval.remove(
            request.params.spotId,
            request.params.observationId,
          );
          return reply.code(204).send();
        } catch (error) {
          return failure(reply, error);
        }
      },
    );
  app.get<{
    Params: { spotId: string };
    Querystring: { after?: string; limit?: string };
  }>(
    "/api/v1/spots/:spotId/observations",
    { onRequest: requireProjectAccess(pool, config) },
    async (request, reply) => {
      try {
        const { after, limit } = request.query;
        if (
          Object.keys(request.query).some(
            (key) => !["after", "limit"].includes(key),
          ) ||
          (after !== undefined && typeof after !== "string") ||
          (limit !== undefined &&
            (typeof limit !== "string" || !/^[1-9]\d*$/.test(limit)))
        )
          throw new StorageFailure(400, "Invalid photograph history query");
        const access = await resolveAccess(request, reply, pool, config);
        if (!access) return reply;
        return await storage.history(
          request.params.spotId,
          after,
          limit === undefined ? maxFeedPageItems : Number(limit),
          access.isAdministrator,
        );
      } catch (error) {
        return failure(reply, error);
      }
    },
  );
  app.get<{ Params: { spotId: string } }>(
    "/api/v1/spots/:spotId/capture-availability",
    { onRequest: requireProjectAccess(pool, config) },
    async (request, reply) => {
      try {
        const access = await resolveAccess(request, reply, pool, config);
        if (!access) return reply;
        return reply
          .header("Cache-Control", "no-store")
          .send(
            await storage.captureAvailability(
              request.params.spotId,
              access.isAdministrator,
            ),
          );
      } catch (error) {
        return failure(reply, error);
      }
    },
  );
  app.get<{ Params: { spotId: string } }>(
    "/api/v1/spots/:spotId",
    { onRequest: requireProjectAccess(pool, config) },
    async (request, reply) => {
      try {
        const access = await resolveAccess(request, reply, pool, config);
        if (!access) return reply;
        return await storage.getSpot(
          request.params.spotId,
          access.isAdministrator,
        );
      } catch (error) {
        return failure(reply, error);
      }
    },
  );
  app.get<{ Params: { observationId: string } }>(
    "/api/v1/observations/:observationId/image",
    { onRequest: requireProjectAccess(pool, config) },
    async (request, reply) => {
      try {
        const access = await resolveAccess(request, reply, pool, config);
        if (!access) return reply;
        const result = await storage.getImage(
          request.params.observationId,
          access.isAdministrator,
        );
        return reply
          .header("Cache-Control", "no-store")
          .header("X-Content-Type-Options", "nosniff")
          .type("image/jpeg")
          .send(result.bytes);
      } catch (error) {
        return failure(reply, error);
      }
    },
  );
  app.get<{ Params: { observationId: string } }>(
    "/api/v1/observations/:observationId/display-image",
    { onRequest: requireProjectAccess(pool, config) },
    async (request, reply) => {
      try {
        const access = await resolveAccess(request, reply, pool, config);
        if (!access) return reply;
        const original = await storage.getImage(
          request.params.observationId,
          access.isAdministrator,
        );
        const result = await displays.get(request.params.observationId, {
          bytes: original.bytes,
          checksum: original.receipt.checksum,
        });
        return reply
          .header("Cache-Control", "no-store")
          .header("X-Content-Type-Options", "nosniff")
          .header("X-Arta-Image-SHA256", result.checksum)
          .header("Content-Length", result.length)
          .type("image/jpeg")
          .send(result.bytes);
      } catch (error) {
        return failure(reply, error);
      }
    },
  );
}
