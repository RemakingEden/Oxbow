import type { Pool, PoolClient } from "pg";

export async function installationId(
  pool: Pool | PoolClient,
): Promise<string | null> {
  const result = await pool.query<{ id: string }>(
    "SELECT id FROM installation WHERE singleton = true",
  );
  return result.rows[0]?.id ?? null;
}
