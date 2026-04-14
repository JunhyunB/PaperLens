import Database from 'better-sqlite3';
import fs from 'fs';
import path from 'path';

function resolveDbPath(): string {
  const explicitDbPath = process.env.PAPERLENS_DB_PATH?.trim();
  if (explicitDbPath) {
    return path.resolve(explicitDbPath);
  }

  const explicitDataDir = process.env.PAPERLENS_DATA_DIR?.trim();
  if (explicitDataDir) {
    return path.resolve(explicitDataDir, 'paperlens.db');
  }

  return path.resolve(process.cwd(), 'data', 'paperlens.db');
}

export function resolveDataDir(): string {
  const explicitDbPath = process.env.PAPERLENS_DB_PATH?.trim();
  if (explicitDbPath) {
    return path.dirname(path.resolve(explicitDbPath));
  }

  const explicitDataDir = process.env.PAPERLENS_DATA_DIR?.trim();
  if (explicitDataDir) {
    return path.resolve(explicitDataDir);
  }

  return path.resolve(process.cwd(), 'data');
}

let _db: Database.Database | null = null;

export function getDb(): Database.Database {
  if (!_db) {
    const dbPath = resolveDbPath();
    fs.mkdirSync(path.dirname(dbPath), { recursive: true });
    _db = new Database(dbPath);
    _db.pragma('journal_mode = WAL');
    _db.pragma('foreign_keys = ON');
    initSchema(_db);
  }
  return _db;
}

function initSchema(db: Database.Database): void {
  db.exec(`
    CREATE TABLE IF NOT EXISTS documents (
      id TEXT PRIMARY KEY,
      filename TEXT NOT NULL,
      hash TEXT UNIQUE NOT NULL,
      page_count INTEGER NOT NULL,
      extractor_version TEXT NOT NULL,
      layout_class TEXT NOT NULL DEFAULT 'single-column',
      created_at TEXT NOT NULL DEFAULT (datetime('now'))
    );

    CREATE TABLE IF NOT EXISTS segments (
      id TEXT PRIMARY KEY,
      doc_id TEXT NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
      page_num INTEGER NOT NULL,
      type TEXT NOT NULL DEFAULT 'paragraph',
      bbox_json TEXT NOT NULL,
      text TEXT NOT NULL,
      reading_order INTEGER NOT NULL,
      UNIQUE(doc_id, page_num, reading_order)
    );

    CREATE TABLE IF NOT EXISTS translations (
      id TEXT PRIMARY KEY,
      segment_id TEXT NOT NULL REFERENCES segments(id) ON DELETE CASCADE,
      translated_text TEXT NOT NULL,
      provider TEXT NOT NULL,
      prompt_version TEXT NOT NULL,
      extractor_version TEXT NOT NULL,
      raw_response TEXT NOT NULL,
      error_code TEXT,
      created_at TEXT NOT NULL DEFAULT (datetime('now')),
      UNIQUE(segment_id, provider, prompt_version, extractor_version)
    );

    CREATE TABLE IF NOT EXISTS jobs (
      id TEXT PRIMARY KEY,
      doc_id TEXT NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
      type TEXT NOT NULL,
      status TEXT NOT NULL DEFAULT 'pending',
      attempts INTEGER NOT NULL DEFAULT 0,
      error TEXT,
      created_at TEXT NOT NULL DEFAULT (datetime('now')),
      updated_at TEXT NOT NULL DEFAULT (datetime('now'))
    );

    CREATE INDEX IF NOT EXISTS idx_segments_doc ON segments(doc_id);
    CREATE INDEX IF NOT EXISTS idx_translations_segment ON translations(segment_id);
    CREATE INDEX IF NOT EXISTS idx_jobs_doc ON jobs(doc_id);
    CREATE INDEX IF NOT EXISTS idx_jobs_status ON jobs(status);
  `);

  // Recovery: reset running jobs to pending on startup
  db.prepare("UPDATE jobs SET status = 'pending', updated_at = datetime('now') WHERE status = 'running'").run();
}
