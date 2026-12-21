CREATE TABLE installs (
  id TEXT PRIMARY KEY,
  token TEXT NOT NULL,
  token_hash TEXT NOT NULL UNIQUE,
  channels TEXT NOT NULL,
  version_key TEXT,
  updated INTEGER NOT NULL
);
CREATE TABLE feeds (
  channel TEXT PRIMARY KEY,
  checked INTEGER NOT NULL,
  manifest TEXT,
  expires INTEGER
);
CREATE TABLE events (
  id TEXT PRIMARY KEY,
  channel TEXT NOT NULL,
  payload TEXT NOT NULL,
  batch TEXT NOT NULL,
  expires INTEGER NOT NULL,
  version_key TEXT
);
CREATE TABLE deliveries (
  event TEXT NOT NULL REFERENCES events(id) ON DELETE CASCADE,
  install TEXT NOT NULL REFERENCES installs(id) ON DELETE CASCADE,
  due INTEGER NOT NULL,
  attempts INTEGER NOT NULL DEFAULT 0,
  state TEXT NOT NULL DEFAULT 'pending',
  PRIMARY KEY(event, install)
);
CREATE INDEX due_deliveries ON deliveries(state, due);
CREATE INDEX by_install ON deliveries(install);
CREATE TABLE locks (id TEXT PRIMARY KEY, until_ms INTEGER NOT NULL);
