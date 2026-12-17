import { createHash } from "node:crypto";
import type { FastifyRequest } from "fastify";
import type { Pool } from "pg";
import { isContributorBlocked } from "./report_storage.js";
import { validId } from "../spots/manifest.js";

export class ContributorFailure extends Error {
  constructor(
    readonly statusCode: 400 | 403,
    readonly code: "invalid_contributor_token" | "contributor_blocked",
    message: string,
  ) {
    super(message);
  }
}

export function contributorIdFor(request: FastifyRequest): string {
  const token = request.headers["x-oxbow-contributor"];
  if (typeof token !== "string" || !validId(token))
    throw new ContributorFailure(
      400,
      "invalid_contributor_token",
      "A UUIDv4 contributor token is required",
    );
  return createHash("sha256").update(token).digest("hex");
}

export async function contributor(
  request: FastifyRequest,
  pool: Pool,
): Promise<string> {
  const contributorId = contributorIdFor(request);
  if (await isContributorBlocked(pool, contributorId))
    throw new ContributorFailure(
      403,
      "contributor_blocked",
      "This contributor is blocked from uploading to this project",
    );
  return contributorId;
}
