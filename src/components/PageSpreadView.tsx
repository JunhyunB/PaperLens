'use client';

import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import type { Segment, Translation } from '@/types';

interface PageSpreadViewProps {
  fileUrl: string | null;
  segments: Segment[];
  translations: Map<string, Translation>;
  jobStatus: string | null;
  hasDocument: boolean;
  onRefresh?: () => void | Promise<void>;
  refreshing?: boolean;
}

interface PageRenderInfo {
  pageNum: number;
  width: number;
  height: number;
  scale: number;
}

export default function PageSpreadView({
  fileUrl,
  segments,
  translations,
  jobStatus,
  hasDocument,
  onRefresh,
  refreshing = false,
}: PageSpreadViewProps) {
  const rootRef = useRef<HTMLDivElement>(null);
  const canvasRefs = useRef<Map<number, HTMLCanvasElement>>(new Map());
  const lastMeasuredWidthRef = useRef(0);
  const [pages, setPages] = useState<PageRenderInfo[]>([]);
  const [rendering, setRendering] = useState(false);
  const [activeSentenceKey, setActiveSentenceKey] = useState<string | null>(null);
  const [zoom, setZoom] = useState(1);
  const [containerWidth, setContainerWidth] = useState(0);
  const [viewportHeight, setViewportHeight] = useState(0);

  const pageSegments = useMemo(() => {
    const grouped = new Map<number, Segment[]>();
    for (const segment of segments) {
      const current = grouped.get(segment.page_num) ?? [];
      current.push(segment);
      grouped.set(segment.page_num, current);
    }
    return grouped;
  }, [segments]);

  useEffect(() => {
    const element = rootRef.current;
    if (!element) return;

    const updateWidth = (nextWidth: number) => {
      const roundedWidth = Math.round(nextWidth);
      if (roundedWidth <= 0 || roundedWidth === lastMeasuredWidthRef.current) {
        return;
      }

      lastMeasuredWidthRef.current = roundedWidth;
      setContainerWidth(roundedWidth);
    };

    updateWidth(element.clientWidth);

    const observer = new ResizeObserver((entries) => {
      const entry = entries[0];
      if (!entry) return;
      updateWidth(entry.contentRect.width);
    });
    observer.observe(element);

    return () => observer.disconnect();
  }, []);

  useEffect(() => {
    const updateViewportHeight = () => setViewportHeight(window.innerHeight);
    updateViewportHeight();
    window.addEventListener('resize', updateViewportHeight);
    return () => window.removeEventListener('resize', updateViewportHeight);
  }, []);

  const fitPdfScale = useMemo(() => {
    const safeWidth = Math.max(containerWidth, 0);
    if (safeWidth === 0 || pages.length === 0 || viewportHeight === 0) return 1;

    const page = pages[0];
    if (safeWidth >= 1280) {
      const availableWidth = Math.max(320, safeWidth - 420 - 16 - 32);
      const availableHeight = Math.max(320, viewportHeight * 0.75 - 24);
      return Math.min(availableWidth / page.width, availableHeight / page.height);
    }
    const availableWidth = Math.max(280, safeWidth - 32);
    const availableHeight = Math.max(320, viewportHeight * 0.75 - 24);
    return Math.min(availableWidth / page.width, availableHeight / page.height);
  }, [containerWidth, pages, viewportHeight]);

  const sentenceSegmenter = useMemo(() => {
    try {
      return new Intl.Segmenter('en', { granularity: 'sentence' });
    } catch {
      return null;
    }
  }, []);

  const translationSentenceSegmenter = useMemo(() => {
    try {
      return new Intl.Segmenter('ko', { granularity: 'sentence' });
    } catch {
      return null;
    }
  }, []);

  useEffect(() => {
    if (!fileUrl) {
      if (!fileUrl) setPages([]);
      return;
    }

    let cancelled = false;

    const render = async () => {
      setRendering(true);

      try {
        const pdfjsLib = await import('pdfjs-dist/legacy/build/pdf.mjs');
        pdfjsLib.GlobalWorkerOptions.workerSrc = '/pdf.worker.min.mjs';
        const pdf = await pdfjsLib.getDocument(fileUrl).promise;
        const outputScale = window.devicePixelRatio || 1;
        const baseScale = 1.35;
        const nextPages: PageRenderInfo[] = [];

        for (let pageNum = 1; pageNum <= pdf.numPages; pageNum++) {
          const page = await pdf.getPage(pageNum);
          const viewport = page.getViewport({ scale: baseScale });
          nextPages.push({
            pageNum,
            width: viewport.width,
            height: viewport.height,
            scale: baseScale,
          });
        }

        if (cancelled) return;
        setPages(nextPages);

        requestAnimationFrame(async () => {
          for (const pageInfo of nextPages) {
            if (cancelled) return;

            const canvas = canvasRefs.current.get(pageInfo.pageNum);
            if (!canvas) continue;

            const page = await pdf.getPage(pageInfo.pageNum);
            const viewport = page.getViewport({ scale: baseScale });
            canvas.width = Math.floor(viewport.width * outputScale);
            canvas.height = Math.floor(viewport.height * outputScale);
            canvas.style.width = `${viewport.width}px`;
            canvas.style.height = `${viewport.height}px`;

            const ctx = canvas.getContext('2d');
            if (!ctx) continue;

            await page.render({
              canvasContext: ctx,
              canvas,
              viewport,
              transform: outputScale === 1 ? undefined : [outputScale, 0, 0, outputScale, 0, 0],
            }).promise;
          }

          if (!cancelled) {
            setRendering(false);
          }
        });
      } catch (error) {
        console.error('Page spread render error:', error);
        if (!cancelled) {
          setRendering(false);
        }
      }
    };

    void render();

    return () => {
      cancelled = true;
    };
  }, [fileUrl]);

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
        {jobStatus === 'running'
          ? '번역 중...'
          : jobStatus === 'completed'
            ? '번역 완료'
            : jobStatus === 'failed'
              ? '번역 실패'
              : '대기 중'}
      </span>
    );
  };

  const splitSentences = (text: string, locale: 'source' | 'translation'): string[] => {
    const segmenter = locale === 'source' ? sentenceSegmenter : translationSentenceSegmenter;
    if (segmenter) {
      const parts = Array.from(segmenter.segment(text))
        .map((item) => item.segment.trim())
        .filter(Boolean);
      if (parts.length > 0) {
        return parts;
      }
    }

    return text
      .split(/(?<=[.!?])\s+/)
      .map((part) => part.trim())
      .filter(Boolean);
  };

  const getSentenceBucketCount = (segment: Segment, translation?: Translation): number => {
    const sourceCount = splitSentences(segment.text, 'source').length || 1;
    const translationCount = translation
      ? splitSentences(translation.translated_text, 'translation').length || 1
      : 1;
    return Math.max(sourceCount, translationCount, 1);
  };

  const getBucketKey = (segmentId: string, bucketIndex: number) => `${segmentId}:${bucketIndex}`;

  const changeZoom = useCallback((delta: number) => {
    setZoom((current) => {
      const next = Number((current + delta).toFixed(2));
      return Math.min(2.4, Math.max(0.6, next));
    });
  }, []);

  const handlePdfWheelZoom = useCallback(
    (event: React.WheelEvent<HTMLDivElement>) => {
      // Trackpad pinch in Chromium is exposed as wheel + ctrlKey.
      if (!event.ctrlKey) {
        return;
      }

      event.preventDefault();
      changeZoom(event.deltaY < 0 ? 0.1 : -0.1);
    },
    [changeZoom]
  );

  if (!fileUrl) {
    return (
      <div className="flex-1 min-w-0 w-full h-full overflow-y-auto bg-[#eceff4] px-6 py-5">
        <div ref={rootRef} className="mx-auto w-full max-w-[1800px]">
          <div className="sticky top-0 z-20 mb-4 flex items-center justify-between rounded-2xl border border-slate-200 bg-white/90 px-4 py-3 backdrop-blur">
            <div>
              <h2 className="text-lg font-semibold text-slate-900">페이지 번역 보기</h2>
              <p className="text-xs text-slate-500">각 PDF 페이지와 해당 번역을 한 카드에 묶었습니다</p>
            </div>
            <div className="flex items-center gap-2">
              {onRefresh && (
                <button
                  type="button"
                  onClick={() => void onRefresh()}
                  disabled={refreshing || !hasDocument}
                  className="px-3 py-1.5 text-xs rounded-md border border-slate-200 bg-white text-slate-600 hover:bg-slate-100 disabled:opacity-50 disabled:cursor-not-allowed"
                >
                  {refreshing ? '불러오는 중...' : '번역 새로고침'}
                </button>
              )}
              {getStatusBadge()}
            </div>
          </div>

          <div className="flex min-h-[70vh] items-center justify-center text-gray-400">
            <div className="text-center">
              <p className="mb-2 text-lg">논문 링크를 붙여넣거나 PDF를 업로드하세요</p>
              <p className="text-sm">arXiv 링크 또는 single-column PDF 지원</p>
            </div>
          </div>
        </div>
      </div>
    );
  }

  return (
    <div className="flex-1 min-w-0 w-full h-full overflow-y-auto bg-[#eceff4] px-6 py-5">
      <div ref={rootRef} className="mx-auto w-full max-w-[1800px]">
        <div className="sticky top-0 z-20 mb-4 flex items-center justify-between rounded-2xl border border-slate-200 bg-white/90 px-4 py-3 backdrop-blur">
          <div>
            <h2 className="text-lg font-semibold text-slate-900">페이지 번역 보기</h2>
            <p className="text-xs text-slate-500">각 PDF 페이지와 해당 번역을 한 카드에 묶었습니다</p>
          </div>
          <div className="flex items-center gap-2">
            <div className="flex items-center gap-1 rounded-lg border border-slate-200 bg-white px-1 py-1">
              <button
                type="button"
                onClick={() => changeZoom(-0.1)}
                className="h-7 w-7 rounded-md text-sm text-slate-600 hover:bg-slate-100"
              >
                -
              </button>
              <span className="min-w-14 text-center text-xs font-medium text-slate-600">
                {Math.round(zoom * 100)}%
              </span>
              <button
                type="button"
                onClick={() => changeZoom(0.1)}
                className="h-7 w-7 rounded-md text-sm text-slate-600 hover:bg-slate-100"
              >
                +
              </button>
            </div>
            {onRefresh && (
              <button
                type="button"
                onClick={() => void onRefresh()}
                disabled={refreshing || !hasDocument}
                className="px-3 py-1.5 text-xs rounded-md border border-slate-200 bg-white text-slate-600 hover:bg-slate-100 disabled:opacity-50 disabled:cursor-not-allowed"
              >
                {refreshing ? '불러오는 중...' : '번역 새로고침'}
              </button>
            )}
            {getStatusBadge()}
          </div>
        </div>

        <div className="space-y-6">
          {pages.map((page) => {
            const items = pageSegments.get(page.pageNum) ?? [];

            return (
              <section
                key={page.pageNum}
                className="rounded-[28px] border border-slate-200 bg-white p-4 shadow-[0_18px_60px_rgba(15,23,42,0.08)]"
              >
                <div className="mb-4 flex items-center justify-between px-1">
                  <div className="flex items-center gap-2 text-sm font-medium text-slate-700">
                    <span className="rounded-full bg-slate-900 px-2.5 py-1 text-xs text-white">Page</span>
                    <span>{page.pageNum} / {pages.length}</span>
                  </div>
                  <span className="text-xs text-slate-400">
                    {items.length > 0 ? `${items.length} segments` : '세그먼트 없음'}
                  </span>
                </div>

                <div className="grid grid-cols-1 gap-4 items-start xl:grid-cols-[minmax(0,1fr)_420px]">
                  <div className="min-w-0 rounded-2xl border border-slate-200 bg-slate-100 p-4">
                    <div
                      className="overflow-auto rounded-xl bg-slate-200/60 p-3"
                      style={{ height: '75vh' }}
                      onWheel={handlePdfWheelZoom}
                    >
                      <div
                        className="relative"
                        style={{
                          width: `${page.width * fitPdfScale * zoom}px`,
                          height: `${page.height * fitPdfScale * zoom}px`,
                        }}
                      >
                        <div
                          className="absolute left-0 top-0 rounded-lg bg-white p-2 shadow-sm"
                          style={{
                            width: `${page.width}px`,
                            height: `${page.height}px`,
                            transform: `scale(${fitPdfScale * zoom})`,
                            transformOrigin: 'top left',
                          }}
                        >
                          <canvas
                            ref={(node) => {
                              if (!node) {
                                canvasRefs.current.delete(page.pageNum);
                                return;
                              }
                              canvasRefs.current.set(page.pageNum, node);
                              node.style.width = '100%';
                              node.style.height = '100%';
                            }}
                            className="block h-full w-full"
                          />
                          <div className="absolute inset-0">
                            {items.map((seg) => {
                              const translation = translations.get(seg.id);
                              const bucketCount = getSentenceBucketCount(seg, translation);
                              const bbox = JSON.parse(seg.bbox_json) as {
                                x: number;
                                y: number;
                                width: number;
                                height: number;
                              };

                              return Array.from({ length: bucketCount }, (_, index) => {
                                const key = getBucketKey(seg.id, index);
                                const boxHeightPercent = (bbox.height / page.height) * 100 / bucketCount;
                                const topPercent = (bbox.y / page.height) * 100 + boxHeightPercent * index;
                                const leftPercent = (bbox.x / page.width) * 100;
                                const widthPercent = (bbox.width / page.width) * 100;
                                const isActive = activeSentenceKey === key;

                                return (
                                  <button
                                    key={key}
                                    type="button"
                                    aria-label={`sentence-${key}`}
                                    onMouseEnter={() => setActiveSentenceKey(key)}
                                    onMouseLeave={() => setActiveSentenceKey(null)}
                                    className={`absolute rounded-md border transition-colors ${
                                      isActive
                                        ? 'border-blue-500 bg-blue-200/40'
                                        : 'border-transparent bg-transparent hover:border-blue-300/80 hover:bg-blue-100/25'
                                    }`}
                                    style={{
                                      top: `${topPercent}%`,
                                      left: `${leftPercent}%`,
                                      width: `${widthPercent}%`,
                                      height: `${Math.max(2, boxHeightPercent)}%`,
                                    }}
                                  />
                                );
                              });
                            })}
                          </div>
                        </div>
                      </div>
                    </div>
                  </div>

                  <div
                    className="overflow-y-auto rounded-2xl border border-slate-200 bg-slate-50 px-5 py-4"
                    style={{
                      minHeight: 420,
                      maxHeight: '75vh',
                    }}
                  >
                    <div className="mb-3 flex items-center justify-between">
                      <div>
                        <p className="text-sm font-semibold text-slate-800">번역</p>
                        <p className="text-xs text-slate-500">이 박스 안에서만 스크롤됩니다</p>
                      </div>
                    </div>

                    {items.length === 0 && (
                      <p className="text-sm text-slate-400">이 페이지에서 추출된 본문이 없습니다.</p>
                    )}

                    {items.map((seg) => {
                      const translation = translations.get(seg.id);
                      const isHeading = seg.type === 'heading';
                      const isFormula = seg.type === 'formula';
                      const translationSentences = translation
                        ? splitSentences(translation.translated_text, 'translation')
                        : [];
                      const sourceSentences = splitSentences(seg.text, 'source');
                      const bucketCount = getSentenceBucketCount(seg, translation);

                      return (
                        <div key={seg.id} className={`mb-4 last:mb-0 ${isHeading ? 'mt-6' : ''}`}>
                          {translation ? (
                            <div
                              className={`leading-8 text-slate-800 ${
                                isHeading ? 'text-xl font-bold tracking-tight' : 'text-[15px]'
                              } ${
                                isFormula
                                  ? 'font-mono text-sm bg-white p-2 rounded border border-slate-200'
                                  : ''
                              }`}
                            >
                              {(translationSentences.length > 0 ? translationSentences : [translation.translated_text]).map(
                                (sentence, index, arr) => {
                                  const bucketIndex = Math.min(
                                    bucketCount - 1,
                                    Math.floor((index / Math.max(arr.length, 1)) * bucketCount)
                                  );
                                  const key = getBucketKey(seg.id, bucketIndex);
                                  const isActive = activeSentenceKey === key;

                                  return (
                                    <span
                                      key={key}
                                      onMouseEnter={() => setActiveSentenceKey(key)}
                                      onMouseLeave={() => setActiveSentenceKey(null)}
                                      className={`rounded px-1 py-0.5 transition-colors ${
                                        isActive ? 'bg-blue-100 text-blue-900' : 'hover:bg-slate-100'
                                      }`}
                                    >
                                      {sentence}
                                      {index < arr.length - 1 ? ' ' : ''}
                                    </span>
                                  );
                                }
                              )}
                            </div>
                          ) : jobStatus === 'running' || rendering ? (
                            <div className="h-5 rounded bg-slate-200 animate-pulse" />
                          ) : (
                            <div className="text-[15px] italic leading-8 text-slate-400">
                              {(sourceSentences.length > 0 ? sourceSentences : [seg.text]).map((sentence, index, arr) => {
                                const bucketIndex = Math.min(
                                  bucketCount - 1,
                                  Math.floor((index / Math.max(arr.length, 1)) * bucketCount)
                                );
                                const key = getBucketKey(seg.id, bucketIndex);
                                const isActive = activeSentenceKey === key;

                                return (
                                  <span
                                    key={key}
                                    onMouseEnter={() => setActiveSentenceKey(key)}
                                    onMouseLeave={() => setActiveSentenceKey(null)}
                                    className={`rounded px-1 py-0.5 transition-colors ${
                                      isActive ? 'bg-blue-100 text-blue-900' : 'hover:bg-slate-100'
                                    }`}
                                  >
                                    {sentence}
                                    {index < arr.length - 1 ? ' ' : ''}
                                  </span>
                                );
                              })}
                            </div>
                          )}
                        </div>
                      );
                    })}
                  </div>
                </div>
              </section>
            );
          })}
        </div>
      </div>
    </div>
  );
}
