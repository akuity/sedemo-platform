-- scripts/new-migration.sh adds a row here for each demo.
CREATE TABLE release_notes (
    id         SERIAL PRIMARY KEY,
    note       TEXT        NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
