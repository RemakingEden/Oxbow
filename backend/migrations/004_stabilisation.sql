ALTER TABLE observations
    ADD COLUMN publication_state text NOT NULL DEFAULT 'visible'
        CHECK (publication_state IN ('processing', 'visible')),
    ADD COLUMN publication_deadline timestamptz;

CREATE TABLE stabilisation_work (
    work_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    observation_id uuid NOT NULL REFERENCES observations(observation_id),
    spot_id uuid NOT NULL REFERENCES spot_baselines(spot_id),
    reference_observation_id uuid NOT NULL REFERENCES observations(observation_id),
    method text NOT NULL CHECK (method IN ('sift_similarity', 'ecc_rigid', 'sift_perspective')),
    algorithm_version integer NOT NULL CHECK (algorithm_version > 0),
    generation integer NOT NULL CHECK (generation > 0),
    status text NOT NULL CHECK (status IN ('pending', 'running', 'succeeded', 'failed', 'cancelled')),
    required_for_publication boolean NOT NULL DEFAULT false,
    attempt_count integer NOT NULL DEFAULT 0 CHECK (attempt_count >= 0),
    next_attempt_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    lease_expires_at timestamptz,
    claim_token uuid,
    output_path text,
    output_checksum text,
    output_length integer,
    coverage numeric,
    diagnostics jsonb,
    failure_code text,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    UNIQUE (observation_id, method, algorithm_version, generation)
);

CREATE INDEX stabilisation_work_claimable
    ON stabilisation_work (next_attempt_at, work_id)
    WHERE status IN ('pending', 'running');
CREATE INDEX stabilisation_work_spot
    ON stabilisation_work (spot_id, method, observation_id);
