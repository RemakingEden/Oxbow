CREATE TABLE upload_reservations (
    capture_id uuid PRIMARY KEY,
    spot_id uuid NOT NULL,
    checksum text NOT NULL,
    image_bytes integer NOT NULL,
    day date NOT NULL,
    reserved_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX upload_reservations_day_spot ON upload_reservations (day, spot_id);
