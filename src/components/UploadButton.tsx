'use client';

import { useRef, useState } from 'react';

interface UploadButtonProps {
  onUpload: (file: File) => void;
  onUrlSubmit: (url: string) => void;
  loading: boolean;
}

export default function UploadButton({ onUpload, onUrlSubmit, loading }: UploadButtonProps) {
  const inputRef = useRef<HTMLInputElement>(null);
  const [urlValue, setUrlValue] = useState('');

  const handleChange = (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    if (file) {
      onUpload(file);
      e.target.value = '';
    }
  };

  const handleUrlSubmit = (e: React.FormEvent) => {
    e.preventDefault();
    const trimmed = urlValue.trim();
    if (trimmed) {
      onUrlSubmit(trimmed);
      setUrlValue('');
    }
  };

  return (
    <div className="flex items-center gap-2">
      <form onSubmit={handleUrlSubmit} className="flex items-center gap-2">
        <input
          type="text"
          value={urlValue}
          onChange={(e) => setUrlValue(e.target.value)}
          placeholder="arXiv 링크 붙여넣기"
          disabled={loading}
          className="w-64 px-3 py-2 text-sm border rounded-lg focus:outline-none focus:ring-2 focus:ring-blue-500 disabled:opacity-50"
        />
        <button
          type="submit"
          disabled={loading || !urlValue.trim()}
          className="px-4 py-2 bg-blue-600 text-white rounded-lg hover:bg-blue-700 disabled:opacity-50 disabled:cursor-not-allowed transition-colors text-sm font-medium"
        >
          {loading ? '처리 중...' : '열기'}
        </button>
      </form>
      <input
        ref={inputRef}
        type="file"
        accept=".pdf"
        onChange={handleChange}
        className="hidden"
      />
      <button
        onClick={() => inputRef.current?.click()}
        disabled={loading}
        className="px-4 py-2 border border-gray-300 text-gray-700 rounded-lg hover:bg-gray-50 disabled:opacity-50 disabled:cursor-not-allowed transition-colors text-sm font-medium"
      >
        파일 선택
      </button>
    </div>
  );
}
