import { NextRequest, NextResponse } from 'next/server';
import { extractSegments, EXTRACTOR_VERSION } from '@/lib/pdf/extract';
import { hasStoredPdf, storePdfBuffer } from '@/lib/pdf/storage';
import {
  deleteDocument,
  findDocumentByHash,
  insertDocument,
  insertSegments,
  getSegmentsByDoc,
  listDocuments,
  getLatestTranslateJob,
} from '@/lib/db/queries';
import { startJobEngine } from '@/lib/job-engine';

// Ensure job engine is running
startJobEngine();

export async function GET() {
  const docs = listDocuments();
  return NextResponse.json(docs);
}

export async function POST(request: NextRequest) {
  try {
    const formData = await request.formData();
    const file = formData.get('file') as File | null;

    if (!file || !file.name.endsWith('.pdf')) {
      return NextResponse.json({ error: 'PDF file required' }, { status: 400 });
    }

    const buffer = Buffer.from(await file.arrayBuffer());
    const { segments: extracted, page_count, hash } = await extractSegments(buffer);

    // Check cache: same file already processed?
    const existing = findDocumentByHash(hash);
    if (existing && existing.extractor_version === EXTRACTOR_VERSION) {
      if (!hasStoredPdf(existing.hash)) {
        storePdfBuffer(existing.hash, buffer);
      }
      const segments = getSegmentsByDoc(existing.id);
      const job = getLatestTranslateJob(existing.id);
      return NextResponse.json({
        document: existing,
        segments,
        job,
        cached: true,
        viewerUrl: `/api/documents/${existing.id}/pdf`,
      });
    }

    if (existing) {
      deleteDocument(existing.id);
    }

    // Insert new document
    const doc = insertDocument({
      filename: file.name,
      hash,
      page_count,
      extractor_version: EXTRACTOR_VERSION,
      layout_class: 'single-column',
    });
    storePdfBuffer(doc.hash, buffer);

    // Insert segments
    const segments = insertSegments(
      extracted.map((seg) => ({
        doc_id: doc.id,
        page_num: seg.page_num,
        type: seg.type,
        bbox_json: JSON.stringify(seg.bbox),
        text: seg.text,
        reading_order: seg.reading_order,
      }))
    );

    return NextResponse.json({
      document: doc,
      segments,
      cached: false,
      viewerUrl: `/api/documents/${doc.id}/pdf`,
    });
  } catch (error) {
    const message = error instanceof Error ? error.message : 'Unknown error';
    return NextResponse.json({ error: message }, { status: 500 });
  }
}
