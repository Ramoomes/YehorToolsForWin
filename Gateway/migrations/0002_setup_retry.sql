ALTER TABLE setup_reports ADD COLUMN attempts INTEGER NOT NULL DEFAULT 0;
ALTER TABLE setup_reports ADD COLUMN next_attempt_at INTEGER NOT NULL DEFAULT 0;
CREATE INDEX setup_reports_ready ON setup_reports (state, next_attempt_at, created_at, id);
