'use client';

import { useEffect, useRef, useCallback } from 'react';

interface PdfViewerProps {
  fileUrl: string | null;
  onScroll?: (scrollTop: number, scrollHeight: number, clientHeight: number) => void;
}

export default function PdfViewer({ fileUrl, onScroll }: PdfViewerProps) {
  const containerRef = useRef<HTMLDivElement>(null);
  const renderingRef = useRef(false);

  const renderPdf = useCallback(async (url: string) => {
    if (renderingRef.current) return;
    renderingRef.current = true;

    const container = containerRef.current;
    if (!container) return;

    container.innerHTML = '';

    try {
      const pdfjsLib = await import('pdfjs-dist/legacy/build/pdf.mjs');
      pdfjsLib.GlobalWorkerOptions.workerSrc = '/pdf.worker.min.mjs';
      const pdf = await pdfjsLib.getDocument(url).promise;
      const outputScale = window.devicePixelRatio || 1;

      for (let i = 1; i <= pdf.numPages; i++) {
        const page = await pdf.getPage(i);
        const scale = 1.75;
        const viewport = page.getViewport({ scale });

        const pageDiv = document.createElement('div');
        pageDiv.className = 'pdf-page relative mb-2';
        pageDiv.style.width = `${viewport.width}px`;
        pageDiv.style.height = `${viewport.height}px`;

        const canvas = document.createElement('canvas');
        canvas.width = Math.floor(viewport.width * outputScale);
        canvas.height = Math.floor(viewport.height * outputScale);
        canvas.style.width = `${viewport.width}px`;
        canvas.style.height = `${viewport.height}px`;
        pageDiv.appendChild(canvas);

        container.appendChild(pageDiv);

        const ctx = canvas.getContext('2d')!;
        await page.render({
          canvasContext: ctx,
          canvas,
          viewport,
          transform: outputScale === 1 ? undefined : [outputScale, 0, 0, outputScale, 0, 0],
        }).promise;
      }
    } catch (error) {
      console.error('PDF render error:', error);
    } finally {
      renderingRef.current = false;
    }
  }, []);

  useEffect(() => {
    if (fileUrl) {
      renderPdf(fileUrl);
    }
  }, [fileUrl, renderPdf]);

  const handleScroll = useCallback(() => {
    const el = containerRef.current;
    if (el && onScroll) {
      onScroll(el.scrollTop, el.scrollHeight, el.clientHeight);
    }
  }, [onScroll]);

  return (
    <div
      ref={containerRef}
      className="overflow-y-auto h-full bg-gray-100 p-4 flex flex-col items-center"
      onScroll={handleScroll}
    />
  );
}
