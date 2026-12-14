import type { FastifyInstance } from "fastify";
import type { Pool } from "pg";
import type { Config, StabilisationMethod } from "../config.js";
import { requireProjectAccess, resolveAccess } from "../access/access.js";
import { installationId } from "../projects/installation.js";
import { maxFeedPageItems } from "../spots/contract_limits.js";
import { validId } from "../spots/manifest.js";
import { activeAlgorithmVersions } from "./work_store.js";
import type { DerivedStorage } from "./derived_storage.js";
import { AlignedDisplayImages } from "./aligned_display_images.js";

interface StatusRow {
  observation_id: string;
  method: StabilisationMethod | null;
  status: string | null;
  generation: number | null;
  algorithm_version: number | null;
  output_checksum: string | null;
  failure_code: string | null;
}

interface ImageRow {
  work_id: string;
  output_path: string;
  output_checksum: string;
  output_length: number;
}

export function registerStabilisationRoutes(
  app: FastifyInstance,
  pool: Pool,
  config: Config,
  derived: DerivedStorage,
): void {
  const alignedDisplays = new AlignedDisplayImages();
  app.get<{
    Params: { spotId: string };
    Querystring: { after?: string; limit?: string };
  }>(
    "/api/v1/spots/:spotId/stabilisation",
    { onRequest: requireProjectAccess(pool, config) },
    async (request, reply) => {
      const { spotId } = request.params;
      const { after, limit } = request.query;
      if (
        !validId(spotId) ||
        (after !== undefined &&
          (typeof after !== "string" || !validId(after))) ||
        (limit !== undefined &&
          (typeof limit !== "string" || !/^[1-9]\d*$/.test(limit))) ||
        Object.keys(request.query).some(
          (key) => !["after", "limit"].includes(key),
        )
      )
        return reply
          .code(400)
          .send({ error: "Invalid stabilisation status query" });
      const pageSize = limit === undefined ? maxFeedPageItems : Number(limit);
      if (pageSize > maxFeedPageItems)
        return reply
          .code(400)
          .send({ error: "Invalid stabilisation status query" });
      try {
        const access = await resolveAccess(request, reply, pool, config);
        if (!access) return reply;
        const parent = await pool.query(
          "SELECT 1 FROM spot_baselines WHERE spot_id=$1 AND state='complete' AND (removal_state='active' OR (removal_state='marked' AND purge_after>clock_timestamp() AND $2))",
          [spotId, access.isAdministrator],
        );
        if (!parent.rowCount)
          return reply.code(404).send({ error: "Spot not found" });
        if (after !== undefined) {
          const cursor = await pool.query(
            "SELECT 1 FROM observations WHERE observation_id=$1 AND spot_id=$2 AND state='complete' AND publication_state='visible'",
            [after, spotId],
          );
          if (!cursor.rowCount)
            return reply
              .code(400)
              .send({ error: "Invalid stabilisation status cursor" });
        }
        const availableMethods: StabilisationMethod[] = [];
        for (const method of config.stabilisation.enabled
          ? config.stabilisation.methods
          : []) {
          const unfinished = await pool.query(
            `SELECT 1 FROM observations AS observation
             WHERE observation.spot_id=$1 AND observation.kind='repeat'
               AND observation.state='complete' AND observation.publication_state='visible'
               AND NOT EXISTS (
                 SELECT 1 FROM stabilisation_work AS work
                 WHERE work.observation_id=observation.observation_id
                   AND work.method=$2 AND work.algorithm_version=$3
                   AND work.status IN ('succeeded','failed')
                   AND work.generation=(
                     SELECT max(generation) FROM stabilisation_work
                     WHERE observation_id=observation.observation_id
                       AND method=$2 AND algorithm_version=$3
                   )
               ) LIMIT 1`,
            [spotId, method, activeAlgorithmVersions[method]],
          );
          if (!unfinished.rowCount) availableMethods.push(method);
        }
        const rows = (
          await pool.query<StatusRow>(
            `WITH visible AS (
             SELECT observation_id FROM observations
             WHERE spot_id=$1 AND state='complete' AND publication_state='visible'
               AND ($2::uuid IS NULL OR observation_id > $2::uuid)
             ORDER BY observation_id LIMIT $3
           )
           SELECT visible.observation_id, work.method, work.status, work.generation,
                  work.algorithm_version, work.output_checksum, work.failure_code
           FROM visible LEFT JOIN LATERAL (
             SELECT DISTINCT ON (method) method, status, generation,
                    algorithm_version, output_checksum, failure_code
             FROM stabilisation_work
             WHERE observation_id=visible.observation_id
               AND (method, algorithm_version) IN (
                 SELECT enabled.method, enabled.version
                 FROM unnest($4::text[], $5::integer[]) AS enabled(method, version)
               )
             ORDER BY method, generation DESC
           ) AS work ON true
           ORDER BY visible.observation_id, work.method`,
            [
              spotId,
              after ?? null,
              pageSize + 1,
              availableMethods,
              availableMethods.map((method) => activeAlgorithmVersions[method]),
            ],
          )
        ).rows;
        const observations = new Map<string, Record<string, unknown>>();
        for (const row of rows) {
          if (!observations.has(row.observation_id))
            observations.set(row.observation_id, {
              observationId: row.observation_id,
              methods: {},
            });
          if (
            !row.method ||
            row.algorithm_version !== activeAlgorithmVersions[row.method]
          )
            continue;
          const statuses = observations.get(row.observation_id)!
            .methods as Record<string, unknown>;
          statuses[row.method] = {
            state:
              row.status === "succeeded"
                ? "ready"
                : row.status === "failed"
                  ? "failed"
                  : "processing",
            version: row.algorithm_version,
            generation: row.generation,
            checksum: row.status === "succeeded" ? row.output_checksum : null,
            failureCode: row.status === "failed" ? row.failure_code : null,
          };
        }
        const all = [...observations.values()];
        const selected = all.slice(0, pageSize);
        const currentId = await installationId(pool);
        if (!currentId) throw new Error("Installation unavailable");
        return {
          installationId: currentId,
          spotId,
          methods: availableMethods,
          defaultMethod: availableMethods.includes(
            config.stabilisation.defaultMethod as StabilisationMethod,
          )
            ? config.stabilisation.defaultMethod
            : "original",
          observations: selected,
          nextCursor:
            all.length > pageSize ? selected.at(-1)!.observationId : null,
        };
      } catch {
        return reply
          .code(503)
          .send({ error: "Stabilisation status temporarily unavailable" });
      }
    },
  );
  app.get<{
    Params: { observationId: string; method: string };
    Querystring: { format?: string };
  }>(
    "/api/v1/observations/:observationId/stabilised/:method/image",
    { onRequest: requireProjectAccess(pool, config) },
    async (request, reply) => {
      const { observationId, method } = request.params;
      const { format } = request.query;
      if (
        (format !== undefined && format !== "webp") ||
        Object.keys(request.query).some((key) => key !== "format")
      )
        return reply.code(400).send({ error: "Invalid aligned image format" });
      if (!validId(observationId))
        return reply
          .code(400)
          .send({ error: "Invalid observation identifier" });
      if (
        !config.stabilisation.enabled ||
        !config.stabilisation.methods.includes(method as StabilisationMethod)
      )
        return reply.code(404).send({ error: "Stabilised image not found" });
      try {
        const access = await resolveAccess(request, reply, pool, config);
        if (!access) return reply;
        const row = (
          await pool.query<ImageRow>(
            `SELECT work_id, output_path, output_checksum, output_length
           FROM stabilisation_work WHERE observation_id=$1 AND method=$2
             AND algorithm_version=$3 AND status='succeeded'
             AND generation = (SELECT max(generation) FROM stabilisation_work
               WHERE observation_id=$1 AND method=$2 AND algorithm_version=$3)
             AND EXISTS (SELECT 1 FROM observations o JOIN spot_baselines s ON s.spot_id=o.spot_id
               WHERE o.observation_id=$1 AND o.state='complete' AND o.publication_state='visible'
               AND (s.removal_state='active' OR (s.removal_state='marked' AND s.purge_after>clock_timestamp() AND $4)))
           ORDER BY generation DESC LIMIT 1`,
            [
              observationId,
              method,
              activeAlgorithmVersions[method as StabilisationMethod],
              access.isAdministrator,
            ],
          )
        ).rows[0];
        if (!row)
          return reply.code(404).send({ error: "Stabilised image not found" });
        try {
          const bytes = await derived.get(
            row.output_path,
            row.output_checksum,
            row.output_length,
          );
          if (format === "webp") {
            try {
              const display = await alignedDisplays.get(
                bytes,
                row.output_checksum,
              );
              return reply
                .header("Cache-Control", "no-store")
                .header("X-Content-Type-Options", "nosniff")
                .header("X-Arta-Image-SHA256", display.checksum)
                .header("Content-Length", display.bytes.length)
                .type("image/webp")
                .send(display.bytes);
            } catch {
              return reply.code(503).send({
                error: "Aligned display image temporarily unavailable",
              });
            }
          }
          return reply
            .header("Cache-Control", "no-store")
            .header("X-Content-Type-Options", "nosniff")
            .type("image/png")
            .send(bytes);
        } catch {
          await pool.query(
            "UPDATE stabilisation_work SET status='cancelled', failure_code='derived_unavailable', output_path=NULL, output_checksum=NULL, output_length=NULL, updated_at=clock_timestamp() WHERE work_id=$1 AND status='succeeded'",
            [row.work_id],
          );
          return reply
            .code(503)
            .send({ error: "Stabilised image temporarily unavailable" });
        }
      } catch {
        return reply
          .code(503)
          .send({ error: "Stabilised image temporarily unavailable" });
      }
    },
  );
  app.get<{ Params: { observationId: string } }>(
    "/api/v1/observations/:observationId/publication",
    { onRequest: requireProjectAccess(pool, config) },
    async (request, reply) => {
      const { observationId } = request.params;
      if (!validId(observationId))
        return reply
          .code(400)
          .send({ error: "Invalid observation identifier" });
      try {
        const access = await resolveAccess(request, reply, pool, config);
        if (!access) return reply;
        const row = (
          await pool.query<{ publication_state: "processing" | "visible" }>(
            "SELECT o.publication_state FROM observations o JOIN spot_baselines s ON s.spot_id=o.spot_id WHERE o.observation_id=$1 AND o.state='complete' AND (s.removal_state='active' OR (s.removal_state='marked' AND s.purge_after>clock_timestamp() AND $2))",
            [observationId, access.isAdministrator],
          )
        ).rows[0];
        if (!row)
          return reply.code(404).send({ error: "Observation not found" });
        const currentId = await installationId(pool);
        if (!currentId) throw new Error("Installation unavailable");
        return reply.header("Cache-Control", "no-store").send({
          installationId: currentId,
          observationId,
          publicationState: row.publication_state,
        });
      } catch {
        return reply
          .code(503)
          .send({ error: "Publication status temporarily unavailable" });
      }
    },
  );
}
