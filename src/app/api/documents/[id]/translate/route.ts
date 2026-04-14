import { NextRequest, NextResponse } from 'next/server';
import { getDocument, getLatestTranslateJob, createJob } from '@/lib/db/queries';
import { executeJobById, startJobEngine } from '@/lib/job-engine';

export async function POST(
  _request: NextRequest,
  { params }: { params: Promise<{ id: string }> }
) {
  const { id } = await params;
  const doc = getDocument(id);
  if (!doc) {
    return NextResponse.json({ error: 'Document not found' }, { status: 404 });
  }

  // Check if there's already a pending/running translate job
  const existing = getLatestTranslateJob(id);
  if (existing && (existing.status === 'pending' || existing.status === 'running')) {
    return NextResponse.json({ job: existing, message: 'Translation already in progress' });
  }

  const job = createJob(id, 'translate');

  // Ensure engine is running
  startJobEngine();
  void executeJobById(job.id);

  return NextResponse.json({ job });
}
