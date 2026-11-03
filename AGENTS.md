<!-- BEGIN:nextjs-agent-rules -->
# This is NOT the Next.js you know

This version has breaking changes — APIs, conventions, and file structure may all differ from your training data. Read the relevant guide in `node_modules/next/dist/docs/` before writing any code. Heed deprecation notices.
<!-- END:nextjs-agent-rules -->

# PaperLens Agent Guide

This is the canonical project-specific `AGENTS.md` for code work in `~/workspace/PaperLens`.
Instructions from the Obsidian vault root do not automatically apply when Codex is launched from this workspace path.

## Purpose
PaperLens is a local-first paper reading app that:
- loads a PDF or paper URL
- extracts paragraph-level text segments
- translates them through CLI-based AI providers
- stores documents, segments, translations, and jobs in SQLite

Read [PROJECT_OVERVIEW.md](./PROJECT_OVERVIEW.md) first for a project summary.
Use [PROJECT_UPDATES.md](./PROJECT_UPDATES.md) as the dated running log of meaningful changes and improvements.

## Instruction Scope
This file governs the entire repository unless a deeper `AGENTS.md` overrides it.

## Repository Priorities
- Preserve the MVP shape: PDF viewer on the left, translation panel on the right.
- Preserve the canonical domain rule: translation unit = sync unit = `segment`.
- Prefer small, reviewable changes over broad rewrites.
- Reuse existing patterns before introducing new abstractions.
- Do not add new dependencies unless explicitly requested.

## Project Map
- `src/app`: Next.js app routes and API routes
- `src/components`: UI components such as PDF viewer, upload UI, translation panel
- `src/lib/pdf`: PDF extraction logic
- `src/lib/db`: SQLite schema and query helpers
- `src/lib/providers`: AI provider abstraction and CLI-backed providers
- `src/lib/job-engine`: in-process async job execution
- `data/`: local SQLite database files

## Path And Runtime Rules
- Assume this repository may move directories again. Avoid hardcoding absolute filesystem paths.
- Prefer environment-driven paths for persistent storage.
- Current DB path contract:
  - `PAPERLENS_DB_PATH`
  - `PAPERLENS_DATA_DIR/paperlens.db`
  - fallback: `<cwd>/data/paperlens.db`
- Keep browser-facing asset URLs relative to the app root unless there is a strong reason not to.

## Documentation Rules
- When behavior, architecture, workflow, or operating assumptions materially change, update docs in the same task.
- Keep `PROJECT_OVERVIEW.md` focused on what the project is and how it works.
- Keep `README.md` as the broader planning/architecture document unless intentionally restructuring docs.

## Update Log Rules
- Record meaningful updates in `PROJECT_UPDATES.md`.
- Use explicit dates in `YYYY-MM-DD` format.
- Append new entries at the top so the newest update is first.
- Each dated entry should separate:
  - implemented updates
  - improvements
  - open issues or follow-up notes when relevant
- Do not add trivial noise entries for formatting-only changes unless the user asks for exhaustive logging.

## Coding Rules
- Before changing Next.js behavior, inspect the relevant guide under `node_modules/next/dist/docs/`.
- Keep provider-specific CLI parsing inside `src/lib/providers/`.
- Keep DB access inside `src/lib/db/` helpers rather than scattering SQL.
- Prefer adaptive configuration over machine-specific assumptions.
- Preserve cache behavior keyed by file/segment content plus provider/prompt/extractor versions.

## Verification
- After code changes, run the relevant checks that exist in the repo.
- Minimum expectation for normal code changes:
  - `npm run lint`
  - `npx tsc --noEmit`
  - `npm run build`
- If a check is noisy because of existing repo state, report that clearly and isolate whether your change introduced new failures.
- For docs-only changes, lightweight verification is acceptable.

## Agent Behavior
- Start by reading the smallest set of files needed to build context.
- Do not rewrite broad project docs unless the task requires it.
- When adding new project conventions, encode them here so future runs inherit them.
