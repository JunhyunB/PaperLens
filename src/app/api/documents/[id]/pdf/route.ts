import fs from 'fs';
import { NextRequest, NextResponse } from 'next/server';
import { getDocument } from '@/lib/db/queries';
import { getStoredPdfPath } from '@/lib/pdf/storage';

export async function GET(
  _request: NextRequest,
  { params }: { params: Promise<{ id: string }> }
) {
  const { id } = await params;
  const doc = getDocument(id);

  if (!doc) {
    return NextResponse.json({ error: 'Document not found' }, { status: 404 });
  }

  const pdfPath = getStoredPdfPath(doc.hash);
  if (!fs.existsSync(pdfPath)) {
    return NextResponse.json({ error: 'Stored PDF not found' }, { status: 404 });
  }

  const file = fs.readFileSync(pdfPath);
  return new NextResponse(new Uint8Array(file), {
    headers: {
      'Content-Type': 'application/pdf',
      'Content-Disposition': `inline; filename="${doc.filename}"`,
      'Cache-Control': 'private, max-age=3600',
    },
  });
}
