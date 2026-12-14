CREATE TABLE observations (
    observation_id uuid PRIMARY KEY,
    spot_id uuid NOT NULL REFERENCES spot_baselines(spot_id),
    kind text NOT NULL CHECK (kind IN ('baseline', 'repeat')),
    metadata jsonb NOT NULL,
    fingerprint text NOT NULL,
    staged_name text NOT NULL,
    state text NOT NULL CHECK (state IN ('pending', 'complete')),
    received_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE UNIQUE INDEX one_baseline_per_spot ON observations (spot_id) WHERE kind = 'baseline';
INSERT INTO observations (observation_id,spot_id,kind,metadata,fingerprint,staged_name,state,received_at)
SELECT observation_id,spot_id,'baseline',metadata,fingerprint,staged_name,state,received_at FROM spot_baselines;
