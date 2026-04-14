'use client';

import { useRef, useEffect, useCallback } from 'react';
import type { Segment, Translation } from '@/types';

interface TranslationPanelProps {
  segments: Segment[];
  translations: Map<string, Translation>;
  jobStatus: string | null;
  syncScrollRatio: number;
  onRefresh?: () => void | Promise<void>;
  refreshing?: boolean;
}

export default function TranslationPanel({
  segments,
  translations,
  jobStatus,
  syncScrollRatio,
  onRefresh,
  refreshing = false,
}: TranslationPanelProps) {
  const containerRef = useRef<HTMLDivElement>(null);
  const isUserScrolling = useRef(false);
  const scrollTimeout = useRef<ReturnType<typeof setTimeout>>(undefined);

  // Sync scroll from PDF viewer
  useEffect(() => {
    const el = containerRef.current;
    if (!el || isUserScrolling.current) return;

    const targetScroll = syncScrollRatio * (el.scrollHeight - el.clientHeight);
    el.scrollTop = targetScroll;
  }, [syncScrollRatio]);

  const handleScroll = useCallback(() => {
    isUserScrolling.current = true;
    if (scrollTimeout.current) clearTimeout(scrollTimeout.current);
    scrollTimeout.current = setTimeout(() => {
      isUserScrolling.current = false;
    }, 150);
  }, []);

  const pages = segments.reduce<Array<{ pageNum: number; items: Segment[] }>>((acc, segment) => {
    const current = acc[acc.length - 1];
    if (current && current.pageNum === segment.page_num) {
      current.items.push(segment);
      return acc;
    }

    acc.push({ pageNum: segment.page_num, items: [segment] });
    return acc;
  }, []);
  const totalPages = pages.length;

  const getStatusBadge = () => {
    if (!jobStatus) return null;
    const colors: Record<string, string> = {
      pending: 'bg-yellow-100 text-yellow-800',
      running: 'bg-blue-100 text-blue-800',
      completed: 'bg-green-100 text-green-800',
      failed: 'bg-red-100 text-red-800',
    };
    return (
      <span className={`inline-block px-2 py-1 text-xs rounded ${colors[jobStatus] || 'bg-gray-100'}`}>
        {jobStatus === 'running' ? '번역 중...' : jobStatus === 'completed' ? '번역 완료' : jobStatus === 'failed' ? '번역 실패' : '대기 중'}
      </span>
    );
  };

  return (
    <div
      ref={containerRef}
      className="overflow-y-auto h-full bg-slate-50 p-6"
      onScroll={handleScroll}
    >
      <div className="max-w-3xl mx-auto space-y-5">
        <div className="flex items-center justify-between mb-1 sticky top-0 bg-slate-50/95 py-2 z-10 backdrop-blur border-b border-slate-200">
          <h2 className="text-lg font-semibold text-gray-800">번역</h2>
          <div className="flex items-center gap-2">
            {onRefresh && (
              <button
                type="button"
                onClick={() => void onRefresh()}
                disabled={refreshing || segments.length === 0}
                className="px-3 py-1.5 text-xs rounded-md border border-slate-200 bg-white text-slate-600 hover:bg-slate-100 disabled:opacity-50 disabled:cursor-not-allowed"
              >
                {refreshing ? '불러오는 중...' : '번역 새로고침'}
              </button>
            )}
            {getStatusBadge()}
          </div>
        </div>

        {segments.length === 0 && (
          <p className="text-gray-400 text-center mt-20">
            PDF를 업로드하면 번역이 여기에 표시됩니다
          </p>
        )}

        {pages.map((page) => (
          <section
            key={page.pageNum}
            className="overflow-hidden rounded-2xl border border-slate-200 bg-white shadow-[0_10px_28px_rgba(15,23,42,0.08)]"
          >
            <div className="flex items-center justify-between gap-4 border-b border-slate-200 bg-slate-50 px-4 py-3">
              <div className="flex items-center gap-3">
                <div className="flex h-8 w-8 items-center justify-center rounded-full bg-blue-600 text-xs font-semibold text-white">
                  번역
                </div>
                <div>
                  <p className="text-sm font-semibold text-slate-800">Translation Page</p>
                  <p className="text-xs text-slate-500">페이지 단위 번역 카드</p>
                </div>
              </div>
              <div className="text-sm font-medium text-slate-600">
                {page.pageNum} / {totalPages}
              </div>
            </div>

            <div className="px-5 py-4">
              {page.items.map((seg) => {
                const translation = translations.get(seg.id);
                const isHeading = seg.type === 'heading';
                const isFormula = seg.type === 'formula';

                return (
                  <div
                    key={seg.id}
                    data-segment-id={seg.id}
                    className={`mb-4 last:mb-0 ${isHeading ? 'mt-6' : ''}`}
                  >
                    {translation ? (
                      <p className={`leading-8 text-slate-800 ${
                        isHeading ? 'text-xl font-bold tracking-tight' : 'text-[15px]'
                      } ${isFormula ? 'font-mono text-sm bg-slate-50 p-2 rounded border border-slate-200' : ''}`}>
                        {translation.translated_text}
                      </p>
                    ) : jobStatus === 'running' ? (
                      <div className="h-5 bg-slate-100 rounded animate-pulse" />
                    ) : (
                      <p className={`leading-8 text-slate-400 italic ${
                        isHeading ? 'text-xl font-bold tracking-tight' : 'text-[15px]'
                      }`}>
                        {seg.text}
                      </p>
                    )}
                  </div>
                );
              })}
            </div>
          </section>
        ))}
      </div>
    </div>
  );
}
