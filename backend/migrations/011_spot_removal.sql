ALTER TABLE spot_baselines
    ADD COLUMN removal_state text NOT NULL DEFAULT 'active'
        CHECK (removal_state IN ('active', 'marked', 'purging')),
    ADD COLUMN recycled_at timestamptz,
    ADD COLUMN purge_after timestamptz;

ALTER TABLE spot_baselines ADD CONSTRAINT spot_removal_timestamps CHECK (
    (removal_state = 'active' AND recycled_at IS NULL AND purge_after IS NULL)
    OR (removal_state <> 'active' AND recycled_at IS NOT NULL AND purge_after IS NOT NULL)
);

CREATE INDEX spot_baselines_removal_due ON spot_baselines (purge_after, spot_id)
    WHERE removal_state <> 'active';

CREATE TABLE purged_spots (
    spot_id uuid PRIMARY KEY,
    purged_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
