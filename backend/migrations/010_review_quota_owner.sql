ALTER TABLE upload_reservations ADD COLUMN review_id uuid;
CREATE INDEX upload_reservations_review_owner
    ON upload_reservations (review_id, capture_id)
    WHERE review_id IS NOT NULL;
