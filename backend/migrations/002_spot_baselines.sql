CREATE TABLE spot_baselines (
    spot_id uuid PRIMARY KEY,
    observation_id uuid NOT NULL UNIQUE,
    metadata jsonb NOT NULL,
    fingerprint text NOT NULL,
    staged_name text NOT NULL,
    state text NOT NULL CHECK (state IN ('pending', 'complete')),
    received_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
