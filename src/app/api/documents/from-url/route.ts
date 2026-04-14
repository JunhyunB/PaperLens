import { NextRequest, NextResponse } from 'next/server';
import dns from 'node:dns/promises';
import { extractSegments, EXTRACTOR_VERSION } from '@/lib/pdf/extract';
import { hasStoredPdf, storePdfBuffer } from '@/lib/pdf/storage';
import {
  deleteDocument,
  findDocumentByHash,
  insertDocument,
  insertSegments,
  getSegmentsByDoc,
  getLatestTranslateJob,
} from '@/lib/db/queries';
import { startJobEngine } from '@/lib/job-engine';

startJobEngine();

const MAX_PDF_SIZE_BYTES = 25 * 1024 * 1024;
const FETCH_TIMEOUT_MS = 15_000;

function isPrivateOrLocalAddress(address: string): boolean {
  const normalized = address.trim().toLowerCase();

  if (
    normalized === '127.0.0.1' ||
    normalized === '0.0.0.0' ||
    normalized === '::1' ||
    normalized === 'localhost'
  ) {
    return true;
  }

  if (normalized.startsWith('10.')) return true;
  if (normalized.startsWith('192.168.')) return true;
  if (normalized.startsWith('169.254.')) return true;

  const parts = normalized.split('.');
  if (parts.length === 4) {
    const first = Number(parts[0]);
    const second = Number(parts[1]);
    if (first === 172 && second >= 16 && second <= 31) {
      return true;
    }
  }

  if (
    normalized.startsWith('fc') ||
    normalized.startsWith('fd') ||
    normalized.startsWith('fe80:')
  ) {
    return true;
  }

  return false;
}

async function validatePdfUrl(rawUrl: string): Promise<URL> {
  let parsed: URL;
  try {
    parsed = new URL(toPdfUrl(rawUrl));
  } catch {
    throw new Error('유효한 URL이 아닙니다');
  }

  if (!['http:', 'https:'].includes(parsed.protocol)) {
    throw new Error('http/https 링크만 지원합니다');
  }

  const hostname = parsed.hostname.trim().toLowerCase();
  if (!hostname) {
    throw new Error('호스트가 없는 URL입니다');
  }

  if (isPrivateOrLocalAddress(hostname)) {
    throw new Error('로컬 또는 사설 네트워크 주소는 허용되지 않습니다');
  }

  const records = await dns.lookup(hostname, { all: true });
  if (records.some((record) => isPrivateOrLocalAddress(record.address))) {
    throw new Error('로컬 또는 사설 네트워크 주소로 해석되는 URL은 허용되지 않습니다');
  }

  return parsed;
}

function toPdfUrl(url: string): string {
  const trimmed = url.trim();

  // arXiv abstract -> PDF: https://arxiv.org/abs/2401.12345 -> https://arxiv.org/pdf/2401.12345.pdf
  const arxivAbs = trimmed.match(/arxiv\.org\/abs\/([^\s?#]+)/);
  if (arxivAbs) {
    return `https://arxiv.org/pdf/${arxivAbs[1]}.pdf`;
  }

  // arXiv PDF link already
  if (/arxiv\.org\/pdf\//.test(trimmed)) {
    return trimmed.endsWith('.pdf') ? trimmed : trimmed + '.pdf';
  }

  // Direct PDF link
  if (trimmed.endsWith('.pdf')) {
    return trimmed;
  }

  return trimmed;
}

function filenameFromUrl(url: string): string {
  const arxivMatch = url.match(/arxiv\.org\/pdf\/([^\s?#]+)/);
  if (arxivMatch) {
    return arxivMatch[1].replace(/\//g, '_').replace(/\.pdf$/, '') + '.pdf';
  }
  const parts = url.split('/');
  const last = parts[parts.length - 1] || 'paper.pdf';
  return last.endsWith('.pdf') ? last : last + '.pdf';
}

export async function POST(request: NextRequest) {
  try {
    const { url } = await request.json();

    if (!url || typeof url !== 'string') {
      return NextResponse.json({ error: 'URL required' }, { status: 400 });
    }

    const validatedUrl = await validatePdfUrl(url);
    const pdfUrl = validatedUrl.toString();

    // Download PDF
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), FETCH_TIMEOUT_MS);
    const res = await fetch(pdfUrl, {
      headers: { 'User-Agent': 'PaperLens/1.0' },
      redirect: 'follow',
      signal: controller.signal,
    });
    clearTimeout(timeout);

    if (!res.ok) {
      return NextResponse.json(
        { error: `PDF 다운로드 실패: ${res.status} ${res.statusText}` },
        { status: 400 }
      );
    }

    const contentType = res.headers.get('content-type') || '';
    if (!contentType.includes('pdf') && !pdfUrl.endsWith('.pdf')) {
      return NextResponse.json(
        { error: '링크가 PDF가 아닙니다' },
        { status: 400 }
      );
    }

    const contentLength = Number(res.headers.get('content-length') || '0');
    if (contentLength > MAX_PDF_SIZE_BYTES) {
      return NextResponse.json(
        { error: 'PDF 파일이 너무 큽니다. 25MB 이하만 지원합니다' },
        { status: 400 }
      );
    }

    const arrayBuffer = await res.arrayBuffer();
    if (arrayBuffer.byteLength > MAX_PDF_SIZE_BYTES) {
      return NextResponse.json(
        { error: 'PDF 파일이 너무 큽니다. 25MB 이하만 지원합니다' },
        { status: 400 }
      );
    }

    const buffer = Buffer.from(arrayBuffer);
    const filename = filenameFromUrl(pdfUrl);

    const { segments: extracted, page_count, hash } = await extractSegments(buffer);

    // Cache check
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

    const doc = insertDocument({
      filename,
      hash,
      page_count,
      extractor_version: EXTRACTOR_VERSION,
      layout_class: 'single-column',
    });
    storePdfBuffer(doc.hash, buffer);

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
    if (error instanceof Error && error.name === 'AbortError') {
      return NextResponse.json({ error: 'PDF 다운로드 시간이 초과되었습니다' }, { status: 408 });
    }

    const message = error instanceof Error ? error.message : 'Unknown error';
    return NextResponse.json({ error: message }, { status: 500 });
  }
}
