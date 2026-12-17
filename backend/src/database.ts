import { readFile } from "node:fs/promises";
import type { Pool } from "pg";

// All backend versions must use the same key to serialize schema upgrades.
const migrationAdvisoryLockKey = 1947202611;

export async function migrate(pool: Pool): Promise<void> {
  const client = await pool.connect();
  let discardClient = false;
  try {
    await client.query("BEGIN");
    await client.query("SELECT pg_advisory_xact_lock($1)", [
      migrationAdvisoryLockKey,
    ]);
    await client.query(
      "CREATE TABLE IF NOT EXISTS schema_migrations (version integer PRIMARY KEY)",
    );
    const migrations = [
      "001_installation.sql",
      "002_spot_baselines.sql",
      "003_observations.sql",
      "004_stabilisation.sql",
      "005_review_staging.sql",
      "006_review_promotion.sql",
      "007_spot_descriptions.sql",
      "008_upload_quotas.sql",
      "009_review_result_paths.sql",
      "010_review_quota_owner.sql",
      "011_spot_removal.sql",
      "012_observation_removal.sql",
      "013_photo_reports.sql",
    ];
    for (const [index, filename] of migrations.entries()) {
      const version = index + 1;
      const existing = await client.query(
        "SELECT version FROM schema_migrations WHERE version = $1",
        [version],
      );
      if (existing.rowCount === 0) {
        const sql = await readFile(
          new URL(`../migrations/${filename}`, import.meta.url),
          "utf8",
        );
        await client.query(sql);
        await client.query(
          "INSERT INTO schema_migrations (version) VALUES ($1)",
          [version],
        );
      }
    }
    await client.query("COMMIT");
  } catch (error) {
    try {
      await client.query("ROLLBACK");
    } catch {
      discardClient = true;
      console.error("Migration rollback failed; database client discarded");
    }
    throw error;
  } finally {
    client.release(discardClient);
  }
}
