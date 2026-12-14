ALTER TABLE observations DROP CONSTRAINT observations_publication_state_check;
ALTER TABLE observations ADD CONSTRAINT observations_publication_state_check
    CHECK (publication_state IN ('processing', 'visible', 'deleting'));

CREATE TABLE purged_observations (
    observation_id uuid PRIMARY KEY,
    purged_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE INDEX observations_deleting ON observations (observation_id)
    WHERE publication_state = 'deleting';
