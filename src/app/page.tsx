'use client';

import { useState, useCallback, useRef } from 'react';
import PageSpreadView from '@/components/PageSpreadView';
import UploadButton from '@/components/UploadButton';
import type { Segment, Translation } from '@/types';

export default function Home() {
  const [fileUrl, setFileUrl] = useState<string | null>(null);
  const [documentId, setDocumentId] = useState<string | null>(null);
  const [segments, setSegments] = useState<Segment[]>([]);
  const [translations, setTranslations] = useState<Map<string, Translation>>(new Map());
  const [jobStatus, setJobStatus] = useState<string | null>(null);
  const [loading, setLoading] = useState(false);
  const [refreshingTranslations, setRefreshingTranslations] = useState(false);
  const [filename, setFilename] = useState<string>('');
  const pollingRef = useRef<ReturnType<typeof setInterval>>(undefined);

  const pollJobStatus = useCallback((jId: string, dId: string) => {
    if (pollingRef.current) clearInterval(pollingRef.current);

    pollingRef.current = setInterval(async () => {
      try {
        const res = await fetch(`/api/jobs/${jId}`);
        const job = await res.json();
        setJobStatus(job.status);

        if (job.status === 'completed' || job.status === 'failed') {
          clearInterval(pollingRef.current);
          pollingRef.current = undefined;

          if (job.status === 'completed') {
            const tRes = await fetch(`/api/documents/${dId}/translations`);
            const { translations: tList } = await tRes.json();
            const tMap = new Map<string, Translation>();
            for (const t of tList) {
              tMap.set(t.segment_id, t);
            }
            setTranslations(tMap);
          }
        }
      } catch (err) {
        console.error('Poll error:', err);
      }
    }, 2000);
  }, []);

  const loadTranslations = useCallback(async (dId: string) => {
    const tRes = await fetch(`/api/documents/${dId}/translations`);
    const { translations: tList } = await tRes.json();
    const tMap = new Map<string, Translation>();
    for (const t of tList) {
      tMap.set(t.segment_id, t);
    }
    setTranslations(tMap);
  }, []);

  const handleRefreshTranslations = useCallback(async () => {
    let targetDocumentId = documentId;
    if (!targetDocumentId) {
      const docsRes = await fetch('/api/documents');
      const docs = await docsRes.json();
      if (Array.isArray(docs) && docs.length > 0) {
        targetDocumentId = docs[0].id;
        setDocumentId(targetDocumentId);
      }
    }

    if (!targetDocumentId) return;

    setRefreshingTranslations(true);
    try {
      await loadTranslations(targetDocumentId);
    } catch (err) {
      console.error('Translation refresh error:', err);
      alert('번역 새로고침 중 오류가 발생했습니다');
    } finally {
      setRefreshingTranslations(false);
    }
  }, [documentId, loadTranslations]);

  const handleUpload = useCallback(async (file: File) => {
    setLoading(true);
    setFilename(file.name);

    try {
      const url = URL.createObjectURL(file);
      setFileUrl(url);

      const formData = new FormData();
      formData.append('file', file);
      const res = await fetch('/api/documents', { method: 'POST', body: formData });
      const data = await res.json();

      if (!res.ok) {
        alert(data.error || 'Upload failed');
        setLoading(false);
        return;
      }

      setDocumentId(data.document.id);
      setFileUrl(data.viewerUrl ?? url);
      setSegments(data.segments);

      // If cached, load translations directly
      if (data.cached && data.job?.status === 'completed') {
        await loadTranslations(data.document.id);
        setJobStatus('completed');
        setLoading(false);
        return;
      }

      // Start translation job
      const jobRes = await fetch(`/api/documents/${data.document.id}/translate`, { method: 'POST' });
      const jobData = await jobRes.json();
      setJobStatus(jobData.job.status);

      pollJobStatus(jobData.job.id, data.document.id);
    } catch (err) {
      console.error('Upload error:', err);
      alert('업로드 중 오류가 발생했습니다');
    } finally {
      setLoading(false);
    }
  }, [loadTranslations, pollJobStatus]);

  const handleUrlSubmit = useCallback(async (url: string) => {
    setLoading(true);
    setFilename(url);

    try {
      const res = await fetch('/api/documents/from-url', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ url }),
      });
      const data = await res.json();

      if (!res.ok) {
        alert(data.error || 'URL 처리 실패');
        setLoading(false);
        return;
      }

      setDocumentId(data.document.id);
      setFileUrl(data.viewerUrl ?? null);
      setSegments(data.segments);

      if (data.cached && data.job?.status === 'completed') {
        await loadTranslations(data.document.id);
        setJobStatus('completed');
        setLoading(false);
        return;
      }

      const jobRes = await fetch(`/api/documents/${data.document.id}/translate`, { method: 'POST' });
      const jobData = await jobRes.json();
      setJobStatus(jobData.job.status);
      pollJobStatus(jobData.job.id, data.document.id);
    } catch (err) {
      console.error('URL error:', err);
      alert('URL 처리 중 오류가 발생했습니다');
    } finally {
      setLoading(false);
    }
  }, [loadTranslations, pollJobStatus]);

  const hasDocument = Boolean(fileUrl || segments.length > 0);

  return (
    <div className="flex flex-col h-screen">
      <header className="flex items-center justify-between px-6 py-3 border-b bg-white shadow-sm">
        <div className="flex items-center gap-4">
          <h1 className="text-xl font-bold text-gray-900">PaperLens</h1>
          {filename && (
            <span className="text-sm text-gray-500 truncate max-w-md">{filename}</span>
          )}
        </div>
        {hasDocument && (
          <UploadButton onUpload={handleUpload} onUrlSubmit={handleUrlSubmit} loading={loading} />
        )}
      </header>

      <main className="flex flex-1 overflow-hidden">
        {hasDocument ? (
          <PageSpreadView
            fileUrl={fileUrl}
            segments={segments}
            translations={translations}
            jobStatus={jobStatus}
            hasDocument={Boolean(documentId)}
            onRefresh={handleRefreshTranslations}
            refreshing={refreshingTranslations}
          />
        ) : (
          <div className="flex flex-1 items-center justify-center bg-[#eceff4] px-6">
            <div className="w-full max-w-xl rounded-[28px] border border-slate-200 bg-white px-8 py-10 text-center shadow-[0_20px_60px_rgba(15,23,42,0.08)]">
              <p className="mb-3 text-2xl font-semibold text-slate-900">
                논문 링크를 붙여넣거나 PDF를 업로드하세요
              </p>
              <p className="mb-6 text-sm text-slate-500">
                arXiv 링크 또는 single-column PDF 지원
              </p>
              <div className="flex justify-center">
                <UploadButton
                  onUpload={handleUpload}
                  onUrlSubmit={handleUrlSubmit}
                  loading={loading}
                />
              </div>
            </div>
          </div>
        )}
      </main>
    </div>
  );
}
