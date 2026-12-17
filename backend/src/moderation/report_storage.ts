import type { Pool } from "pg";

const reportQueueLimit = 50;

export async function isContributorBlocked(
  pool: Pool,
  contributorId: string,
): Promise<boolean> {
  const result = await pool.query(
    "SELECT 1 FROM blocked_contributors WHERE id = $1",
    [contributorId],
  );
  return result.rowCount === 1;
}

export async function recordReport(
  pool: Pool,
  observationId: string,
  reason: string,
  reporterId: string,
): Promise<"missing" | "own" | "accepted"> {
  // Return eligibility even when another viewer already supplied this reason.
  const eligible = await pool.query(
    `WITH photo AS (
       SELECT o.observation_id, o.contributor_id IS NOT DISTINCT FROM $3 AS own FROM observations o JOIN spot_baselines s USING (spot_id)
       WHERE o.observation_id = $1 AND o.state = 'complete'
         AND o.publication_state = 'visible' AND s.removal_state = 'active'
     ), submitted AS (
       INSERT INTO photo_reports (observation_id, reason)
       SELECT observation_id, $2 FROM photo WHERE NOT own ON CONFLICT DO NOTHING
     )
     SELECT own FROM photo`,
    [observationId, reason, reporterId],
  );
  if (!eligible.rowCount) return "missing";
  return eligible.rows[0].own ? "own" : "accepted";
}

interface ReportSummary {
  id: string;
  spot: string;
  kind: "baseline" | "repeat";
  reasons: string[];
  blockable: boolean;
}

export async function listReports(pool: Pool): Promise<ReportSummary[]> {
  const result = await pool.query<ReportSummary>(
    `SELECT o.observation_id AS id, o.spot_id AS spot, o.kind,
            array_agg(r.reason ORDER BY r.reason) AS reasons,
            o.contributor_id IS NOT NULL AND b.id IS NULL AS blockable
     FROM photo_reports r JOIN observations o USING (observation_id)
     JOIN spot_baselines s USING (spot_id)
     LEFT JOIN blocked_contributors b ON b.id = o.contributor_id
     WHERE s.removal_state = 'active' AND o.publication_state = 'visible'
     GROUP BY o.observation_id, b.id
     ORDER BY min(r.created_at), o.observation_id LIMIT $1`,
    [reportQueueLimit],
  );
  return result.rows;
}

export async function dismissReports(
  pool: Pool,
  observationId: string,
): Promise<void> {
  await pool.query("DELETE FROM photo_reports WHERE observation_id = $1", [
    observationId,
  ]);
}

export async function blockReportedContributor(
  pool: Pool,
  observationId: string,
): Promise<boolean> {
  const result = await pool.query(
    `INSERT INTO blocked_contributors (id)
     SELECT DISTINCT contributor_id FROM observations JOIN photo_reports USING (observation_id)
     WHERE observation_id = $1 AND contributor_id IS NOT NULL
     ON CONFLICT DO NOTHING`,
    [observationId],
  );
  return result.rowCount === 1;
}

const blockedContributorLimit = 50;

export async function listBlockedContributors(
  pool: Pool,
  after?: string,
): Promise<{ contributors: string[]; nextCursor: string | null }> {
  const result = await pool.query<{ id: string }>(
    `SELECT id FROM blocked_contributors
     WHERE id > $1 ORDER BY id ASC LIMIT $2`,
    [after ?? "", blockedContributorLimit + 1],
  );
  const contributors = result.rows
    .slice(0, blockedContributorLimit)
    .map((row) => row.id);
  return {
    contributors,
    nextCursor:
      result.rows.length > blockedContributorLimit
        ? (contributors.at(-1) ?? null)
        : null,
  };
}

export async function unblockContributor(
  pool: Pool,
  id: string,
): Promise<void> {
  await pool.query("DELETE FROM blocked_contributors WHERE id = $1", [id]);
}
