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
): Promise<boolean> {
  const values = [observationId, reason];
  const inserted = await pool.query(
    `INSERT INTO photo_reports (observation_id, reason)
     SELECT observations.observation_id, $2
     FROM observations JOIN spot_baselines USING (spot_id)
     WHERE observations.observation_id = $1 AND observations.state = 'complete'
       AND publication_state = 'visible' AND removal_state = 'active'
     ON CONFLICT DO NOTHING`,
    values,
  );
  if (inserted.rowCount === 1) return true;
  // A concurrent submission can commit after the insert's snapshot.
  const existing = await pool.query(
    "SELECT 1 FROM photo_reports WHERE observation_id = $1 AND reason = $2",
    values,
  );
  return existing.rowCount === 1;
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
