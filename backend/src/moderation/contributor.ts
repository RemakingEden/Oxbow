import { createHash } from "node:crypto";
import type { FastifyRequest } from "fastify";
import type { Pool } from "pg";
import { isContributorBlocked } from "./report_storage.js";

const contributorTokenPattern = /^[a-f0-9]{64}$/;

export class ContributorFailure extends Error {
  constructor(
    readonly statusCode: 400 | 403,
    readonly code: "invalid_contributor_token" | "contributor_blocked",
    message: string,
  ) {
    super(message);
  }
}

export async function contributor(
  request: FastifyRequest,
  pool: Pool,
): Promise<string | null> {
  const token = request.headers["x-oxbow-contributor"];
  // Older clients did not send a token. Never group unrelated legacy photos together.
  if (token === undefined) return null;
  if (typeof token !== "string" || !contributorTokenPattern.test(token))
    throw new ContributorFailure(
      400,
      "invalid_contributor_token",
      "Invalid contributor token",
    );
  const contributorId = createHash("sha256").update(token).digest("hex");
  if (await isContributorBlocked(pool, contributorId))
    throw new ContributorFailure(
      403,
      "contributor_blocked",
      "This contributor is blocked from uploading to this project",
    );
  return contributorId;
}
