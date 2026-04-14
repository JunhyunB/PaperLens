---
project: PaperLens
status: planning
created: 2026-04-12
tags: [project, ai, paper-reader, tool]
---

# PaperLens - Localhost Paper Reader with CLI-based AI

## 개요
기존 ChatGPT Pro / Claude Max 구독의 CLI(Codex CLI)를 활용해 추가 API 비용 없이 학술 논문을 번역/분석하는 localhost 웹앱.

- "local"은 UI 호스팅을 의미 (AI 추론은 CLI를 통해 클라우드 모델 호출)
- Moonlight(themoonlight.io) 대체 목적

## Scope Boundary
- 지원: 디지털 텍스트 레이어가 있는 PDF (arXiv, ACL Anthology 등)
- 미지원 (MVP): 스캔본 PDF, OCR 필요 문서
- 미지원 (MVP): 3단 이상 복잡 레이아웃
- 추후 검토: 2-column 레이아웃 (Phase 2에서 reading order 정규화)

## 아키텍처

```
Browser (localhost:3000)
┌──────────────────┐  ┌──────────────────────┐
│ 원문 PDF (좌)     │  │ 번역본 전문 (우)      │
│ pdf.js 렌더링     │←→│ 스크롤 동기화          │
│ hover -> 하이라이트│  │ 블록 단위 번역         │
│ Figure click      │  │                       │
└──────────────────┘  └──────────────────────┘
         │
    Next.js API Routes (UI/API only)
         │
    Job Engine (in-process async queue, concurrency=1)
         │
    SQLite (documents, segments, translations, jobs, figures)
         │
    AI Provider (abstracted: CodexCliProvider -> ClaudeCliProvider)
```

### Layer 구성

**Layer 1 - Frontend**: Next.js 15 + React 19 + pdf.js + Tailwind CSS
**Layer 2 - API**: Next.js API Routes (job 제출/상태 조회만)
**Layer 3 - Job Engine**: in-process async queue, 단일 동시성. Job runner는 Next.js 서버 프로세스 내 singleton으로 app bootstrap 시 초기화. dev/prod 동일 진입점.
**Layer 4 - Data**: SQLite (better-sqlite3)
**Layer 5 - AI Provider**: 추상화된 인터페이스 (raw_response 저장 + error code 포함)

### DB Schema (Phase 1)

```sql
-- Phase 1 canonical unit: segment = paragraph (연속 텍스트 블록)
-- 번역 단위 = 동기화 단위 = segment

documents (
  id TEXT PRIMARY KEY,
  filename TEXT,
  hash TEXT UNIQUE,        -- SHA256 of file
  page_count INTEGER,
  extractor_version TEXT,  -- e.g. "pdfjs-4.0"
  layout_class TEXT,       -- "single-column" | "unsupported"
  created_at TEXT
)

segments (
  id TEXT PRIMARY KEY,
  doc_id TEXT REFERENCES documents(id),
  page_num INTEGER,
  type TEXT,               -- "paragraph" | "heading" | "caption" | "formula"
  bbox_json TEXT,
  text TEXT,
  reading_order INTEGER,
  UNIQUE(doc_id, page_num, reading_order)
)

translations (
  id TEXT PRIMARY KEY,
  segment_id TEXT REFERENCES segments(id),
  translated_text TEXT,
  provider TEXT,
  prompt_version TEXT,
  extractor_version TEXT,
  raw_response TEXT,       -- provider 원본 응답 보관
  error_code TEXT,         -- 실패 사유 코드
  created_at TEXT,
  UNIQUE(segment_id, provider, prompt_version, extractor_version)
)

jobs (
  id TEXT PRIMARY KEY,
  doc_id TEXT REFERENCES documents(id),
  type TEXT,               -- "translate" | "explain"
  status TEXT,             -- "pending" | "running" | "completed" | "failed"
  attempts INTEGER DEFAULT 0,
  error TEXT,
  created_at TEXT,
  updated_at TEXT
)

-- Phase 2에서 추가 예정
-- figures (id, doc_id, page_num, bbox_json, caption_segment_id)
-- segment_alignments (Phase 2 decision point에서 Option A/B 결정 후)
```

### AI Provider Interface
```typescript
interface AiProvider {
  translateSegments(docId: string, segmentIds: string[]): Promise<Translation[]>
  explainFigure(docId: string, figureId: string, contextSegmentIds: string[]): Promise<Explanation>
  summarizeDocument(docId: string): Promise<Summary>
}
// Initial: CodexCliProvider (codex exec)
// Future: ClaudeCliProvider (claude --print)
// CLI output parsing은 provider layer에 격리. 포맷 변경이 앱 전체로 전파되지 않음.
```

### Core Domain Model: Anchorable Segment Graph
- PDF page -> reading-order blocks -> segments (paragraph 단위)
- 각 segment: bbox 좌표, 추출 텍스트, reading order index
- **Phase 1 핵심 규칙: 번역 단위 = 동기화 단위 = segment (paragraph)**
- Translation: segment_id 기준 1:1 연결
- Figure regions: Phase 2에서 도입 (caption_segment_id + bbox_json 중심, image_path는 optional best-effort)

## Cache Strategy
Key: `SHA256(paper_file) + SHA256(segment_text) + prompt_version + provider_id + extractor_version`
Invalidation:
- prompt version 변경 -> 해당 segments 재번역
- provider 변경 -> 해당 segments 재번역
- extractor version 변경 -> 문서 전체 re-parse + 재번역

## Degrade Policies
- **CLI auth 만료**: 모든 job pause, 배너 "CLI 재인증 필요", 재인증 후 resume
- **Translation timeout**: segment "failed" 처리, 원문 + 경고 배지 표시
- **Low alignment confidence** (Phase 2): hover 매핑 비활성, 블록 하이라이트로 degrade
- **미지원 PDF 구조**: 경고 표시, positional alignment 없이 텍스트 번역만 제공

## Job Engine 복구 정책 (MVP)
- Restart 시 `status='running'`인 job -> `status='pending'`으로 리셋 (처음부터 재실행)
- 중간 재개 없음 (checkpoint/heartbeat는 Phase 2+ 검토)
- Idempotency: `translations` 테이블 UNIQUE 제약으로 중복 삽입 방지
- Retry: max 3 attempts, exponential backoff (5s, 15s, 45s)

## 구현 단계

### Phase 1 (MVP) - PDF Viewer + Block Translation

| ID | Acceptance Criteria | Pass 기준 |
|----|---------------------|-----------|
| AC1 | single-column PDF 업로드 -> paragraph 단위 segment 추출 | 테스트 PDF 5종 전부 segment count > 0, 추출 성공률 100% |
| AC2 | 전체 번역 job 완료 -> 우측 패널 번역본 전문 표시 | 모든 segment에 대응 번역 존재, 빈 번역 0건 |
| AC3 | 좌우 스크롤 동기화 | 원문 블록 상단이 뷰포트 진입 시, 대응 번역 블록이 우측 뷰포트 상단 기준 +/-50px 이내 정렬 |
| AC4 | SQLite 저장 + 새로고침 후 유지 | 새로고침 후 번역 재요청 0회, DB에서 즉시 로드 |
| AC5 | 동일 PDF 재업로드 시 캐시 hit | provider CLI 호출 0회, DB 조회만으로 표시 |

### Phase 2 - Sentence Alignment + Figure Explanation

**Decision Point: Alignment 모델 선택**

| 기준 | Option A (derived) | Option B (graph) |
|------|-------------------|------------------|
| 설명 | 번역은 source segment 단위, sentence alignment는 UI derived | 번역측도 target_segments 생성, 양방향 graph |
| 구현 복잡도 | 낮음 | 높음 |
| 정확도 | body text에서 충분, 수식/표 구간 약함 | 전구간 일관적 |
| **결정 규칙** | Phase 1 완료 후 golden corpus에서 paragraph-level hover 정확도 측정. body text 80%+ 달성 시 A 채택. 미달 시 B 검토 |

| ID | Acceptance Criteria | Pass 기준 |
|----|---------------------|-----------|
| AC6 | 문장 hover 정렬 | body text 구간 정확도 80%+ (테스트 PDF 5종) |
| AC7 | confidence degrade | 미달 구간에서 hover 비활성, 블록 하이라이트 표시 |
| AC8 | Figure 설명 | caption + 인접 1-2 문단 컨텍스트 포함 |
| AC9 | 2-column 지원 | reading order 정규화 후 segment 추출 성공 |

### Phase 3 - Obsidian Export

| ID | Acceptance Criteria | Pass 기준 |
|----|---------------------|-----------|
| AC10 | Obsidian 노트 생성 | frontmatter + 번역 전문 + 하이라이트 + figure 설명 포함 |
| AC11 | vault 형식 준수 | 10_INBOX/ 또는 15_Papers/ 템플릿과 diff 0 (구조) |
| AC12 | anchor reference 보존 | 원문 segment id로 역추적 가능 |

## Verification Plan

### Golden PDF Corpus (Phase 1: Type A만 필수)

| Type | 설명 | Phase 1 기대 | Phase 2+ 기대 |
|------|------|-------------|---------------|
| A | single-column, text-only (arXiv) | PASS (필수) | PASS |
| B | two-column, ACL/NeurIPS | FAIL expected (unsupported) | PASS |
| C | equation-heavy | PASS (수식은 원문 유지) | PASS + 설명 |
| D | figure-heavy (CV) | PASS (figure 무시) | PASS + 설명 |
| E | footnote/reference-heavy | PASS (footnote는 별도 segment) | PASS |

### Test Categories + Pass/Fail 기준

| Category | 테스트 | Pass 기준 |
|----------|--------|-----------|
| Segment extraction | golden PDF Type A 5종 파싱 | 전부 crash 없음, segment count > 0 |
| Provider contract | CLI timeout mock | job status "failed", 원문 표시 |
| Provider contract | auth expiry mock | job status "paused", 배너 표시 |
| Provider contract | malformed output | error_code 기록, 재시도 |
| Job idempotency | 동일 job 2회 제출 | translations 중복 0건 |
| Job restart | 프로세스 kill 후 재시작 | running job -> pending 리셋, 재실행 성공 |
| E2E | upload -> translate -> sync | AC1-AC5 전부 pass |
| Cache hit | 동일 PDF 재업로드 | provider 호출 0회 |
| Cache miss | prompt_version 변경 후 재업로드 | 재번역 실행, 새 translations 생성 |

## Tech Stack
- Next.js 15 (App Router)
- React 19
- pdf.js (mozilla)
- better-sqlite3
- Tailwind CSS
- codex exec (initial AI provider)

## ADR (Architecture Decision Records)

### ADR-001: CLI 기반 AI Provider 선택
- **결정**: API 대신 Codex CLI(codex exec) 사용
- **Drivers**: 기존 구독 활용 (추가 비용 0), 로컬 환경 제약
- **대안**: OpenAI API 직접 호출 (비용 발생), 로컬 모델 (품질 부족)
- **선택 이유**: 비용 0 + 최신 모델 품질. 불안정성은 Provider abstraction + Job Engine으로 격리
- **Consequences**: CLI 포맷 변경 시 provider layer만 수정. Auth 만료 대응 필요
- **Follow-ups**: Claude CLI provider 추가, provider health check 구현

### ADR-002: Segment 단위를 Paragraph로 고정 (Phase 1)
- **결정**: MVP에서 번역/동기화/캐시 단위를 paragraph로 통일
- **Drivers**: 문장 단위 정렬의 높은 난이도, MVP 속도
- **대안**: sentence 단위 (정확하지만 정렬 난이도 높음)
- **선택 이유**: paragraph는 pdf.js text layer에서 안정적으로 추출 가능. scroll sync도 단순
- **Consequences**: hover 정밀도는 Phase 2로 이연
- **Follow-ups**: Phase 2에서 Option A/B decision point

### ADR-003: segment_alignments 테이블 Phase 2 이연
- **결정**: MVP에서는 translations(segment_id) 1:1만 사용
- **Drivers**: 번역측 segment entity 미정의 상태에서 alignment graph 도입은 premature
- **선택 이유**: Phase 1 데이터 계약을 최소화하고, Phase 2에서 실측 데이터 기반 결정

## Review History
- 2026-04-12: Architect v1 (Codex/gpt-5.4) - 중간 문서 모델 + 비동기 작업 엔진 중심 재설계 권고
- 2026-04-12: Critic v1 (Codex/gpt-5.4) - ITERATE: acceptance criteria, degrade policy, verification plan 보완 요청
- 2026-04-12: Architect v2 (Codex/gpt-5.4) - 아키텍처 중심축 타당. segment_alignments 이연, extractor_version 추가, job restart 단순화 권고
- 2026-04-12: Critic v2 (Codex/gpt-5.4) - ITERATE: Phase 1 canonical unit 명시, AC 수치화, Option A/B 결정 규칙, pass/fail 기준 요청
- 2026-04-12: v3 최종본 - 모든 피드백 반영 완료
