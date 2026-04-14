import {
  getJob,
  getSegmentsByDoc,
  getTranslationBySegment,
  insertTranslationsBatch,
  updateJobStatus,
  incrementJobAttempts,
  getPendingJobs,
} from '@/lib/db/queries';
import { getProvider, getPromptVersion } from '@/lib/providers';
import { EXTRACTOR_VERSION } from '@/lib/pdf/extract';
import type { Job } from '@/types';

const MAX_ATTEMPTS = 3;
const BACKOFF_BASE = 5000; // 5s, 15s, 45s
const BATCH_SIZE = Math.max(
  1,
  Number.parseInt(process.env.PAPERLENS_TRANSLATION_BATCH_SIZE || '20', 10) || 20
);

const inFlightJobs = new Set<string>();

export function startJobEngine(): void {
  const pendingJobs = getPendingJobs();
  for (const job of pendingJobs) {
    void executeJobById(job.id);
  }
}

export function stopJobEngine(): void {
  inFlightJobs.clear();
}

export async function executeJobById(jobId: string): Promise<void> {
  if (inFlightJobs.has(jobId)) {
    return;
  }

  inFlightJobs.add(jobId);

  try {
    while (true) {
      const job = getJob(jobId);
      if (!job || job.status === 'completed' || job.status === 'failed') {
        return;
      }

      if (job.type === 'translate') {
        await executeTranslateJob(job);
      }

      const refreshed = getJob(jobId);
      if (!refreshed || refreshed.status !== 'pending') {
        return;
      }
    }
  } finally {
    inFlightJobs.delete(jobId);
  }
}

async function executeTranslateJob(job: Job): Promise<void> {
  updateJobStatus(job.id, 'running');
  incrementJobAttempts(job.id);

  try {
    const provider = getProvider();
    const promptVersion = getPromptVersion();
    const segments = getSegmentsByDoc(job.doc_id);

    // Filter segments that need translation (skip already translated)
    const needTranslation = segments.filter(
      (seg) => !getTranslationBySegment(seg.id, provider.name, promptVersion, EXTRACTOR_VERSION)
    );

    if (needTranslation.length === 0) {
      updateJobStatus(job.id, 'completed');
      return;
    }

    // Translate in batches
    for (let i = 0; i < needTranslation.length; i += BATCH_SIZE) {
      const batch = needTranslation.slice(i, i + BATCH_SIZE);
      const input = batch.map((s) => ({ id: s.id, text: s.text }));

      const results = await provider.translateSegments(input, {
        docId: job.doc_id,
        filename: '',
      });

      // Check for auth errors - stop all processing
      const authError = results.find((r) => r.error_code === 'AUTH_EXPIRED');
      if (authError) {
        updateJobStatus(job.id, 'failed', 'AUTH_EXPIRED');
        return;
      }

      // Save successful translations
      const successful = results.filter((r) => !r.error_code);
      if (successful.length > 0) {
        insertTranslationsBatch(
          successful.map((r) => ({
            segment_id: r.segment_id,
            translated_text: r.translated_text,
            provider: provider.name,
            prompt_version: promptVersion,
            extractor_version: EXTRACTOR_VERSION,
            raw_response: r.raw_response,
            error_code: r.error_code || null,
          }))
        );
      }

      // Check for failures in batch
      const failed = results.filter((r) => r.error_code && r.error_code !== 'AUTH_EXPIRED');
      if (failed.length > 0) {
        const currentJob = getJob(job.id);
        if (currentJob && currentJob.attempts >= MAX_ATTEMPTS) {
          updateJobStatus(job.id, 'failed', `Failed segments: ${failed.length}`);
          return;
        }
        // Retry with backoff
        const delay = BACKOFF_BASE * Math.pow(3, (currentJob?.attempts ?? 1) - 1);
        await sleep(delay);
        // Re-queue by setting back to pending
        updateJobStatus(job.id, 'pending');
        return;
      }
    }

    updateJobStatus(job.id, 'completed');
  } catch (error) {
    const currentJob = getJob(job.id);
    const errMsg = error instanceof Error ? error.message : String(error);

    if (currentJob && currentJob.attempts >= MAX_ATTEMPTS) {
      updateJobStatus(job.id, 'failed', errMsg);
    } else {
      // Retry with backoff
      const delay = BACKOFF_BASE * Math.pow(3, (currentJob?.attempts ?? 1) - 1);
      await sleep(delay);
      updateJobStatus(job.id, 'pending');
    }
  }
}

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}
