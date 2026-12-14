ALTER TABLE review_stages DROP CONSTRAINT review_stages_state_check;
ALTER TABLE review_stages ADD CONSTRAINT review_stages_state_check
    CHECK (state IN ('staging', 'processing', 'ready', 'canceled', 'promoted'));
ALTER TABLE review_stages ADD COLUMN promoted_receipt jsonb;

ALTER TABLE review_methods ADD COLUMN algorithm_version integer;
ALTER TABLE review_methods ADD COLUMN output_checksum text;
ALTER TABLE review_methods ADD COLUMN output_length integer;
ALTER TABLE review_methods ADD COLUMN coverage numeric;
ALTER TABLE review_methods ADD COLUMN diagnostics jsonb;
