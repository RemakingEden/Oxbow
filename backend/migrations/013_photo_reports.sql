ALTER TABLE observations ADD COLUMN contributor_id text;
CREATE TABLE blocked_contributors (id text PRIMARY KEY);
CREATE TABLE photo_reports (
    observation_id uuid REFERENCES observations(observation_id) ON DELETE CASCADE,
    reason text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (observation_id, reason)
);
