export interface Document {
  id: string;
  filename: string;
  hash: string;
  page_count: number;
  extractor_version: string;
  layout_class: 'single-column' | 'unsupported';
  created_at: string;
}

export interface Segment {
  id: string;
  doc_id: string;
  page_num: number;
  type: 'paragraph' | 'heading' | 'caption' | 'formula';
  bbox_json: string;
  text: string;
  reading_order: number;
}

export interface BBox {
  x: number;
  y: number;
  width: number;
  height: number;
}

export interface Translation {
  id: string;
  segment_id: string;
  translated_text: string;
  provider: string;
  prompt_version: string;
  extractor_version: string;
  raw_response: string;
  error_code: string | null;
  created_at: string;
}

export type JobType = 'translate' | 'explain';
export type JobStatus = 'pending' | 'running' | 'completed' | 'failed';

export interface Job {
  id: string;
  doc_id: string;
  type: JobType;
  status: JobStatus;
  attempts: number;
  error: string | null;
  created_at: string;
  updated_at: string;
}

export interface TranslationResult {
  segment_id: string;
  translated_text: string;
  raw_response: string;
  error_code?: string;
}

export interface AiProvider {
  name: string;
  translateSegments(
    segments: Array<{ id: string; text: string }>,
    context: { docId: string; filename: string }
  ): Promise<TranslationResult[]>;
}
