# PaperLens

Localhost paper reader: PDF 원문(좌) + AI 번역(우) side-by-side viewer.
CLI 기반 AI provider (codex exec / claude --print)로 추가 API 비용 없이 논문 번역.

## Tech Stack
- Next.js 15 (App Router) + React 19
- pdf.js (PDF 렌더링 + 텍스트 추출)
- better-sqlite3 (데이터 저장)
- Tailwind CSS
- TypeScript (strict)

## Project Structure
```
src/
  app/              # Next.js App Router pages + API routes
    api/            # REST endpoints (documents, jobs, translations)
  lib/
    db/             # SQLite schema, migrations, queries
    job-engine/     # In-process async job queue (concurrency=1)
    providers/      # AI provider abstraction (CodexCliProvider, etc.)
    pdf/            # PDF parsing + segment extraction
  components/       # React components (PdfViewer, TranslationPanel, etc.)
  types/            # Shared TypeScript types
data/               # SQLite DB file (gitignored)
public/             # Static assets
```

## Key Concepts
- **Segment**: paragraph 단위 텍스트 블록 (번역/동기화/캐시 단위)
- **Job**: 비동기 작업 (translate, explain). pending -> running -> completed/failed
- **Cache key**: SHA256(file) + segment_text + prompt_version + provider + extractor_version

## Commands
```bash
npm run dev          # dev server (localhost:3000)
npm run build        # production build
npm run lint         # ESLint
```

## Rules
- 한국어 기본
- AI Provider 인터페이스 변경 시 provider layer에만 격리
- DB 스키마 변경 시 migration 파일로 관리
- segment 단위는 Phase 1에서 paragraph 고정 (ADR-002)
- translations 테이블 UNIQUE 제약으로 idempotency 보장
