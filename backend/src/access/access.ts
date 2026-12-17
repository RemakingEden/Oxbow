import { createHash, timingSafeEqual } from "node:crypto";
import type {
  FastifyInstance,
  FastifyRequest,
  FastifyReply,
  preHandlerHookHandler,
} from "fastify";
import type { Pool } from "pg";
import type { Config } from "../config.js";
import { contributor, ContributorFailure } from "../moderation/contributor.js";
import { installationId } from "../projects/installation.js";
import { isAdministratorSecret } from "./administrator_secret_format.js";

export interface Access {
  installationId: string;
  isAdministrator: boolean;
  canCreateSpots: boolean;
}

export async function resolveAccess(
  request: FastifyRequest,
  reply: FastifyReply,
  pool: Pool,
  config: Config,
): Promise<Access | null> {
  const expected = request.headers["x-rewilding-installation"];
  if (typeof expected !== "string" || !expected) {
    reply.code(400).send({ error: "Project installation header is required" });
    return null;
  }
  let currentInstallationId: string | null;
  try {
    currentInstallationId = await installationId(pool);
  } catch {
    currentInstallationId = null;
  }
  if (!currentInstallationId) {
    reply.code(503).send({ error: "Project temporarily unavailable" });
    return null;
  }
  if (expected !== currentInstallationId) {
    reply.code(409).send({
      error: "Project identity changed. Reconnect before continuing.",
    });
    return null;
  }
  const authorization = request.headers.authorization;
  let isAdministrator = false;
  if (authorization !== undefined) {
    const legacy = /^Bearer (.+)$/i.exec(authorization)?.[1];
    const encoded = /^Oxbow ([A-Za-z0-9_-]+={0,2})$/i.exec(authorization)?.[1];
    const decoded =
      encoded && Buffer.from(encoded, "base64url").toString("utf8");
    const candidate =
      encoded &&
      decoded &&
      Buffer.from(decoded, "utf8").toString("base64url") ===
        encoded.replace(/=+$/, "")
        ? decoded
        : legacy;
    const digest = (value: string) =>
      createHash("sha256").update(value).digest();
    if (
      !candidate ||
      !isAdministratorSecret(candidate) ||
      !timingSafeEqual(digest(candidate), digest(config.adminSecret))
    ) {
      reply
        .code(401)
        .send({ error: "Administrator secret is invalid or has been revoked" });
      return null;
    }
    isAdministrator = true;
  }
  return {
    installationId: currentInstallationId,
    isAdministrator,
    canCreateSpots: isAdministrator || config.allowVisitorSpotCreation,
  };
}

export async function resolveCaptureAccess(
  request: FastifyRequest,
  reply: FastifyReply,
  pool: Pool,
  config: Config,
): Promise<Access | null> {
  reply.header("Cache-Control", "no-store");
  const access = await resolveAccess(request, reply, pool, config);
  if (!access) return null;
  try {
    // Ordinary access discovery also uses this endpoint without a camera.
    if (request.headers["x-oxbow-contributor"] !== undefined)
      await contributor(request, pool);
    return access;
  } catch (error) {
    if (error instanceof ContributorFailure)
      reply
        .code(error.statusCode)
        .send({ code: error.code, error: error.message });
    else reply.code(503).send({ error: "Project temporarily unavailable" });
    return null;
  }
}

export function registerAccess(
  app: FastifyInstance,
  pool: Pool,
  config: Config,
): void {
  app.get("/api/v1/access", async (request, reply) => {
    const access = await resolveCaptureAccess(request, reply, pool, config);
    if (access) return access;
    return reply;
  });
}

export function requireAdministrator(
  pool: Pool,
  config: Config,
): preHandlerHookHandler {
  return async (request, reply) => {
    const access = await resolveAccess(request, reply, pool, config);
    if (access && !access.isAdministrator)
      return reply
        .code(403)
        .send({ error: "Administrator access is required" });
  };
}

export function requireSpotCreation(
  pool: Pool,
  config: Config,
): preHandlerHookHandler {
  return async (request, reply) => {
    const access = await resolveAccess(request, reply, pool, config);
    if (access && !access.canCreateSpots)
      return reply.code(403).send({
        error: "Only administrators may create spots for this project",
      });
  };
}

export function requireProjectAccess(
  pool: Pool,
  config: Config,
): preHandlerHookHandler {
  return async (request, reply) => {
    await resolveAccess(request, reply, pool, config);
  };
}
