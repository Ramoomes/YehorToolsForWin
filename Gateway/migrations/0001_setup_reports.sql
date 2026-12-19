CREATE TABLE setup_reports (
  id TEXT PRIMARY KEY NOT NULL,
  payload TEXT NOT NULL,
  created_at INTEGER NOT NULL DEFAULT (unixepoch()),
  state TEXT NOT NULL DEFAULT 'queued' CHECK (state IN ('queued', 'sending', 'delivered', 'review')),
  issue INTEGER
);
CREATE INDEX setup_reports_queue ON setup_reports (state, created_at, id);
CREATE INDEX setup_reports_expiration ON setup_reports (created_at);
