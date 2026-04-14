import { v4 as uuidv4 } from 'uuid';
import { getDb } from './schema';
import type { Document, Segment, Translation, Job, JobStatus } from '@/types';

// -- Documents --

export function findDocumentByHash(hash: string): Document | undefined {
  return getDb().prepare('SELECT * FROM documents WHERE hash = ?').get(hash) as Document | undefined;
}

export function getDocument(id: string): Document | undefined {
  return getDb().prepare('SELECT * FROM documents WHERE id = ?').get(id) as Document | undefined;
}

export function deleteDocument(id: string): void {
  getDb().prepare('DELETE FROM documents WHERE id = ?').run(id);
}

export function insertDocument(doc: Omit<Document, 'id' | 'created_at'>): Document {
  const id = uuidv4();
  const now = new Date().toISOString();
  getDb().prepare(
    'INSERT INTO documents (id, filename, hash, page_count, extractor_version, layout_class, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)'
  ).run(id, doc.filename, doc.hash, doc.page_count, doc.extractor_version, doc.layout_class, now);
  return getDocument(id)!;
}

export function listDocuments(): Document[] {
  return getDb().prepare('SELECT * FROM documents ORDER BY created_at DESC').all() as Document[];
}

// -- Segments --

export function getSegmentsByDoc(docId: string): Segment[] {
  return getDb().prepare(
    'SELECT * FROM segments WHERE doc_id = ? ORDER BY page_num, reading_order'
  ).all(docId) as Segment[];
}

export function insertSegments(segments: Omit<Segment, 'id'>[]): Segment[] {
  const insert = getDb().prepare(
    'INSERT INTO segments (id, doc_id, page_num, type, bbox_json, text, reading_order) VALUES (?, ?, ?, ?, ?, ?, ?)'
  );
  const ids: string[] = [];
  const tx = getDb().transaction(() => {
    for (const seg of segments) {
      const id = uuidv4();
      ids.push(id);
      insert.run(id, seg.doc_id, seg.page_num, seg.type, seg.bbox_json, seg.text, seg.reading_order);
    }
  });
  tx();
  return getSegmentsByDoc(segments[0]?.doc_id ?? '');
}

// -- Translations --

export function getTranslationsByDoc(docId: string, provider: string, promptVersion: string): Translation[] {
  return getDb().prepare(`
    SELECT t.* FROM translations t
    JOIN segments s ON t.segment_id = s.id
    WHERE s.doc_id = ? AND t.provider = ? AND t.prompt_version = ?
    ORDER BY s.page_num, s.reading_order
  `).all(docId, provider, promptVersion) as Translation[];
}

export function getLatestTranslationsByDoc(docId: string): Translation[] {
  return getDb().prepare(`
    SELECT t.* FROM translations t
    JOIN segments s ON t.segment_id = s.id
    JOIN (
      SELECT t2.segment_id, MAX(t2.created_at) AS latest_created_at
      FROM translations t2
      JOIN segments s2 ON t2.segment_id = s2.id
      WHERE s2.doc_id = ?
      GROUP BY t2.segment_id
    ) latest
      ON latest.segment_id = t.segment_id
     AND latest.latest_created_at = t.created_at
    WHERE s.doc_id = ?
    ORDER BY s.page_num, s.reading_order
  `).all(docId, docId) as Translation[];
}

export function getTranslationBySegment(segmentId: string, provider: string, promptVersion: string, extractorVersion: string): Translation | undefined {
  return getDb().prepare(
    'SELECT * FROM translations WHERE segment_id = ? AND provider = ? AND prompt_version = ? AND extractor_version = ?'
  ).get(segmentId, provider, promptVersion, extractorVersion) as Translation | undefined;
}

export function insertTranslation(t: Omit<Translation, 'id' | 'created_at'>): Translation {
  const id = uuidv4();
  const now = new Date().toISOString();
  getDb().prepare(
    'INSERT OR IGNORE INTO translations (id, segment_id, translated_text, provider, prompt_version, extractor_version, raw_response, error_code, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)'
  ).run(id, t.segment_id, t.translated_text, t.provider, t.prompt_version, t.extractor_version, t.raw_response, t.error_code, now);
  return getDb().prepare('SELECT * FROM translations WHERE id = ?').get(id) as Translation;
}

export function insertTranslationsBatch(translations: Omit<Translation, 'id' | 'created_at'>[]): void {
  const insert = getDb().prepare(
    'INSERT OR IGNORE INTO translations (id, segment_id, translated_text, provider, prompt_version, extractor_version, raw_response, error_code, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)'
  );
  const tx = getDb().transaction(() => {
    const now = new Date().toISOString();
    for (const t of translations) {
      insert.run(uuidv4(), t.segment_id, t.translated_text, t.provider, t.prompt_version, t.extractor_version, t.raw_response, t.error_code, now);
    }
  });
  tx();
}

// -- Jobs --

export function getJob(id: string): Job | undefined {
  return getDb().prepare('SELECT * FROM jobs WHERE id = ?').get(id) as Job | undefined;
}

export function getJobsByDoc(docId: string): Job[] {
  return getDb().prepare('SELECT * FROM jobs WHERE doc_id = ? ORDER BY created_at DESC').all(docId) as Job[];
}

export function getLatestTranslateJob(docId: string): Job | undefined {
  return getDb().prepare(
    "SELECT * FROM jobs WHERE doc_id = ? AND type = 'translate' ORDER BY created_at DESC LIMIT 1"
  ).get(docId) as Job | undefined;
}

export function createJob(docId: string, type: string): Job {
  const id = uuidv4();
  const now = new Date().toISOString();
  getDb().prepare(
    'INSERT INTO jobs (id, doc_id, type, status, attempts, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)'
  ).run(id, docId, type, 'pending', 0, now, now);
  return getJob(id)!;
}

export function updateJobStatus(id: string, status: JobStatus, error?: string): void {
  const now = new Date().toISOString();
  getDb().prepare(
    'UPDATE jobs SET status = ?, error = ?, updated_at = ? WHERE id = ?'
  ).run(status, error ?? null, now, id);
}

export function incrementJobAttempts(id: string): void {
  getDb().prepare(
    "UPDATE jobs SET attempts = attempts + 1, updated_at = datetime('now') WHERE id = ?"
  ).run(id);
}

export function getPendingJobs(): Job[] {
  return getDb().prepare(
    "SELECT * FROM jobs WHERE status = 'pending' ORDER BY created_at ASC"
  ).all() as Job[];
}
