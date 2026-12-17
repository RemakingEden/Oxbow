import type {
  FastifyInstance,
  FastifyError,
  FastifyReply,
  FastifyRequest,
} from "fastify";
import type { Pool } from "pg";
import {
  requireAdministrator,
  requireProjectAccess,
} from "../access/access.js";
import type { Config } from "../config.js";
import { validId } from "../spots/manifest.js";
import {
  blockReportedContributor,
  dismissReports,
  listBlockedContributors,
  listReports,
  recordReport,
  unblockContributor,
} from "./report_storage.js";
import { contributorIdFor, ContributorFailure } from "./contributor.js";

const reportReasons = new Set([
  "Inappropriate content",
  "Privacy concern",
  "Spam or unrelated photo",
  "Contributor abuse",
  "Other",
]);
const invalidReport = { code: "invalid_report", error: "Invalid report" };
const contributorIdPattern = /^[a-f0-9]{64}$/;
const invalidContributorId = {
  code: "invalid_contributor_id",
  error: "Invalid contributor identifier",
};
type Target = { Params: { id: string } };

function parseReason(body: unknown): string | null {
  if (
    !body ||
    typeof body !== "object" ||
    Array.isArray(body) ||
    Object.keys(body).length !== 1 ||
    !("reason" in body) ||
    typeof body.reason !== "string" ||
    !reportReasons.has(body.reason)
  )
    return null;
  return body.reason;
}

function reportFailure(
  error: FastifyError,
  _request: FastifyRequest,
  reply: FastifyReply,
) {
  if (error instanceof ContributorFailure)
    return reply
      .code(error.statusCode)
      .send({ code: error.code, error: error.message });
  if (error.statusCode && error.statusCode >= 400 && error.statusCode < 500)
    throw error;
  return reply.code(503).send({ error: "Project temporarily unavailable" });
}

export function registerReports(
  app: FastifyInstance,
  pool: Pool,
  config: Config,
): void {
  const admin = {
    errorHandler: reportFailure,
    onRequest: requireAdministrator(pool, config),
  };
  app.post<Target>(
    "/api/v1/observations/:id/reports",
    {
      errorHandler: reportFailure,
      onRequest: requireProjectAccess(pool, config),
    },
    async (request, reply) => {
      const reason = parseReason(request.body);
      if (!validId(request.params.id) || !reason)
        return reply.code(400).send(invalidReport);
      // Upload blocks do not take away the ability to report other users.
      const result = await recordReport(
        pool,
        request.params.id,
        reason,
        contributorIdFor(request),
      );
      if (result === "own")
        return reply.code(403).send({
          code: "own_photo",
          error: "You cannot report your own photo",
        });
      if (result === "missing")
        return reply
          .code(404)
          .send({ code: "photo_not_found", error: "Photograph not found" });
      return reply.code(204).send();
    },
  );
  app.get<{ Querystring: { after?: unknown } }>(
    "/api/v1/admin/blocked-contributors",
    admin,
    async (request, reply) => {
      const { after } = request.query;
      if (
        after !== undefined &&
        (typeof after !== "string" || !contributorIdPattern.test(after))
      )
        return reply.code(400).send(invalidContributorId);
      return listBlockedContributors(pool, after);
    },
  );
  app.delete<Target>(
    "/api/v1/admin/blocked-contributors/:id",
    admin,
    async (request, reply) => {
      if (!contributorIdPattern.test(request.params.id))
        return reply.code(400).send(invalidContributorId);
      await unblockContributor(pool, request.params.id);
      return reply.code(204).send();
    },
  );
  app.get("/api/v1/admin/reports", admin, async () => listReports(pool));
  app.delete<Target>(
    "/api/v1/admin/reports/:id",
    admin,
    async (request, reply) => {
      if (!validId(request.params.id))
        return reply.code(400).send(invalidReport);
      await dismissReports(pool, request.params.id);
      return reply.code(204).send();
    },
  );
  app.post<Target>(
    "/api/v1/admin/reports/:id/block",
    admin,
    async (request, reply) => {
      if (!validId(request.params.id))
        return reply.code(400).send(invalidReport);
      if (!(await blockReportedContributor(pool, request.params.id)))
        return reply.code(409).send({
          code: "contributor_not_blockable",
          error: "No reported contributor available to block",
        });
      return reply.code(204).send();
    },
  );
}
