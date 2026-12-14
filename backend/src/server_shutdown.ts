import type { FastifyInstance } from "fastify";
import type { Pool } from "pg";

export async function closeServer(
  app: Pick<FastifyInstance, "close">,
  pool: Pick<Pool, "end">,
): Promise<void> {
  let appCloseFailed = false;
  let appCloseError: unknown;
  try {
    await app.close();
  } catch (error) {
    appCloseFailed = true;
    appCloseError = error;
  }
  try {
    await pool.end();
  } catch (error) {
    if (!appCloseFailed) throw error;
    console.error("Database pool shutdown failed after app closure failed");
  }
  if (appCloseFailed) throw appCloseError;
}
