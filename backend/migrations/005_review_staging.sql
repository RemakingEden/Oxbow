CREATE TABLE review_stages (
    review_id uuid PRIMARY KEY,
    installation_id uuid NOT NULL REFERENCES installation(id),
    capture_id uuid,
    spot_id uuid,
    reference_observation_id uuid,
    image jsonb,
    state text NOT NULL CHECK (state IN ('staging', 'processing', 'ready', 'canceled')),
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    expires_at timestamptz NOT NULL,
    CHECK (state = 'canceled' OR (capture_id IS NOT NULL AND spot_id IS NOT NULL AND image IS NOT NULL))
);

CREATE INDEX review_stages_expiry ON review_stages (expires_at);

CREATE TABLE review_methods (
    review_id uuid NOT NULL REFERENCES review_stages(review_id) ON DELETE CASCADE,
    method text NOT NULL CHECK (method IN ('sift_similarity', 'ecc_rigid', 'sift_perspective')),
    position integer NOT NULL,
    status text NOT NULL CHECK (status IN ('pending', 'running', 'succeeded', 'rejected', 'unavailable')),
    failure_code text,
    lease_expires_at timestamptz,
    claim_token uuid,
    PRIMARY KEY (review_id, method)
);

CREATE INDEX review_methods_claimable ON review_methods (status, lease_expires_at);
