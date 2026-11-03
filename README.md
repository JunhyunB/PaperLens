# PaperLens

arXiv 논문을 한국어로 번역해 읽는 개인용 macOS 앱. 번역문을 글처럼 읽다가 문장에 마우스를 올리면 원문의 대응 문장이 같이 밝아지고, 번역이 끝나면 Obsidian vault의 `10_INBOX/`에 논문 노트가 생긴다.

- 번역 엔진: 설치된 `claude` CLI 또는 `codex` CLI (구독 사용, API 키 없음)
- 논문 구조: arXiv HTML(LaTeXML)에서 섹션·수식·그림·표를 그대로 가져옴. HTML이 없는 PDF는 텍스트 추출로 폴백
- 읽기 화면: SwiftUI 쉘 + WKWebView (KaTeX 수식, 인라인 SVG 그림), 번역 모드 / 대조 모드

## 사용

1. `scripts/build_app.sh --install` 로 `/Applications/PaperLens.app` 설치 (또는 `swift run PaperLens`).
2. 앱에서 ⌘N → arXiv 링크나 id 입력 (PDF 파일을 사이드바에 떨어뜨려도 됨). 가져오기가 끝나면 번역이 자동으로 시작되고, 번역된 문단부터 읽을 수 있다.
3. ⇧⌘O 로 원문 대조, ⇧⌘P 로 원본 PDF 패널, 문단 클릭 시 PDF의 해당 위치로 이동.
4. 설정(⌘,)에서 엔진(Claude/Codex)·모델·동시성·vault 경로를 바꾼다. 번역 완료 시 vault로 자동 내보내기(기본 켜짐).

vault에는 `11_Translations/<논문 제목>/` (translation.json, 번역.md, figures/, paper.pdf)과 `10_INBOX/<논문 제목>.md` (inbox 템플릿 형식, `번역:`·`PDF:` 링크 포함)가 생긴다. 같은 arXiv id의 노트가 이미 있으면 본문은 건드리지 않고 frontmatter에 링크만 더한다.

## CLI

```bash
swift run paperlens-cli import 2404.16130 -o out/2404.16130     # arXiv HTML -> translation.json (+figures)
swift run paperlens-cli import paper.pdf -o out/paper           # PDF: arXiv 스탬프 있으면 HTML 경로, 없으면 폴백
swift run paperlens-cli translate out/2404.16130 --provider codex-cli --limit 10
swift run paperlens-cli show out/2404.16130                     # 원문/번역 문장 대응 확인
swift run paperlens-cli render out/2404.16130                   # preview.html 생성 (브라우저로 확인)
swift run paperlens-cli export-vault out/2404.16130 --vault /path/to/vault
swift run paperlens-cli health                                  # CLI 설치·인증 상태
```

## 설계

- 방향: vault `35_Projects/PaperLens/PaperLens v2 방향성.md`
- 계획·데이터 계약: `PaperLens v2 구현 계획.md`
- 코드 규칙: [CLAUDE.md](./CLAUDE.md)
- 변경 기록: [PROJECT_UPDATES.md](./PROJECT_UPDATES.md)

이전 Next.js 버전은 `legacy-web` 브랜치.
