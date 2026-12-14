ALTER TABLE spot_baselines
    ADD COLUMN description_markdown text NOT NULL DEFAULT ''
        CHECK (char_length(description_markdown) <= 4000),
    ADD COLUMN description_revision integer NOT NULL DEFAULT 0
        CHECK (description_revision >= 0);
