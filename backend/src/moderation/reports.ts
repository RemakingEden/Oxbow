import { createHash } from "node:crypto";
import type { FastifyInstance, FastifyRequest } from "fastify";
import type { Pool } from "pg";
import {
  requireAdministrator,
  requireProjectAccess,
} from "../access/access.js";
import type { Config } from "../config.js";
import { StorageFailure, validId } from "../spots/manifest.js";

export async function contributor(request: FastifyRequest, pool: Pool) {
  const token = request.headers["x-oxbow-contributor"];
  // Older clients did not send a token. Never group unrelated legacy photos together.
  if (token === undefined) return null;
  if (typeof token !== "string" || !/^[a-f0-9]{64}$/.test(token))
    throw new StorageFailure(400, "Invalid contributor token");
  const id = createHash("sha256").update(token).digest("hex");
  if (
    (await pool.query("SELECT 1 FROM blocked_contributors WHERE id=$1", [id]))
      .rowCount
  )
    throw new StorageFailure(
      403,
      "This contributor is blocked from uploading to this project",
    );
  return id;
}

const reasons = new Set([
  "Inappropriate content",
  "Privacy concern",
  "Spam or unrelated photo",
  "Contributor abuse",
  "Other",
]);
type Target = { Params: { id: string } };
export function registerReports(
  app: FastifyInstance,
  pool: Pool,
  config: Config,
) {
  const admin = { onRequest: requireAdministrator(pool, config) };
  app.post<Target & { Body: { reason?: string } }>(
    "/api/v1/observations/:id/reports",
    { onRequest: requireProjectAccess(pool, config) },
    async (req, reply) => {
      const reason = req.body?.reason;
      if (!validId(req.params.id) || !reason || !reasons.has(reason))
        return reply.code(400).send({ error: "Invalid report" });
      // At most one open report per reason per photograph.
      const result = await pool.query(
        `INSERT INTO photo_reports(observation_id,reason)
 SELECT o.observation_id,$2 FROM observations o JOIN spot_baselines s USING(spot_id)
 WHERE o.observation_id=$1 AND o.state='complete' AND o.publication_state='visible' AND s.removal_state='active'
 ON CONFLICT DO NOTHING`,
        [req.params.id, reason],
      );
      if (
        !result.rowCount &&
        !(
          await pool.query(
            "SELECT 1 FROM photo_reports WHERE observation_id=$1 AND reason=$2",
            [req.params.id, reason],
          )
        ).rowCount
      )
        return reply.code(404).send();
      return reply.code(204).send();
    },
  );
  app.get(
    "/api/v1/admin/reports",
    admin,
    async () =>
      (
        await pool.query(`SELECT o.observation_id AS id,o.spot_id AS spot,o.kind,array_agg(r.reason ORDER BY r.reason) AS reasons,
 o.contributor_id IS NOT NULL AND b.id IS NULL AS blockable
 FROM photo_reports r JOIN observations o USING(observation_id) JOIN spot_baselines s USING(spot_id)
 LEFT JOIN blocked_contributors b ON b.id=o.contributor_id
 WHERE s.removal_state='active' AND o.publication_state='visible'
 GROUP BY o.observation_id,b.id ORDER BY min(r.created_at),o.observation_id LIMIT 50`)
      ).rows,
  );
  app.delete<Target>("/api/v1/admin/reports/:id", admin, async (req, reply) => {
    if (!validId(req.params.id)) return reply.code(400).send();
    await pool.query("DELETE FROM photo_reports WHERE observation_id=$1", [
      req.params.id,
    ]);
    return reply.code(204).send();
  });
  app.post<Target>(
    "/api/v1/admin/reports/:id/block",
    admin,
    async (req, reply) => {
      if (!validId(req.params.id)) return reply.code(400).send();
      const result = await pool.query(
        `INSERT INTO blocked_contributors(id) SELECT DISTINCT contributor_id FROM observations JOIN photo_reports USING(observation_id) WHERE observation_id=$1 AND contributor_id IS NOT NULL ON CONFLICT DO NOTHING`,
        [req.params.id],
      );
      return reply.code(result.rowCount ? 204 : 409).send();
    },
  );
}
