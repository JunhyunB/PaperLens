import { NextRequest, NextResponse } from 'next/server';
import { getJob } from '@/lib/db/queries';
import { executeJobById, startJobEngine } from '@/lib/job-engine';

export async function GET(
  _request: NextRequest,
  { params }: { params: Promise<{ id: string }> }
) {
  // Production route workers may not preserve the same singleton process that
  // created the job. Polling this endpoint should also wake the engine.
  startJobEngine();
  const { id } = await params;
  void executeJobById(id);

  const job = getJob(id);
  if (!job) {
    return NextResponse.json({ error: 'Job not found' }, { status: 404 });
  }
  return NextResponse.json(job);
}
