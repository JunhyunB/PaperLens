# PaperLens v2

네이티브 macOS 앱. arXiv 논문을 한국어로 번역해 읽고, 문장 단위로 원문과 대조하며, 결과를 Obsidian vault의 논문 워크플로우(`10_INBOX/`)에 올린다.
PDF 파일은 "레이아웃 유지 모드"로 가져온다: 원본 PDF의 글 덩어리 자리에 한국어를 채운 번역 PDF를 만들고, 원본·번역 PDF를 나란히 놓고 문장을 서로 연결한다.
그 밖의 웹 링크는 "웹 페이지 모드"로 가져온다: 원본 페이지를 앱 안의 웹 뷰에 그대로 띄우고 글자만 그 자리에서 한국어로 바꾼다 (배치·스타일·사이트 스크립트 유지).
방향·설계의 정본은 vault의 `35_Projects/PaperLens/PaperLens v2 방향성.md`, 단계별 계획은 `PaperLens v2 구현 계획.md`.
이전 Next.js 웹앱은 `legacy-web` 브랜치에만 있다.

## 빌드

```bash
swift build                      # 전체 (Core, CLI, 앱)
swift test                       # PaperLensCoreTests
swift run paperlens-cli <cmd>    # UI 없이 파이프라인 실행 (import/translate/show/render/export-vault/health)
scripts/build_app.sh [--install] # build/PaperLens.app 조립 (+ /Applications 설치)
```

Xcode 프로젝트 파일은 없다. Xcode에서는 `Package.swift`를 연다.

## 구조

```
Sources/PaperLensCore/   라이브러리 (UI 없음)
  Model/        Paper, Section, Block, Paragraph, Sentence / Translation, PaperDocument (translation.json)
  Importers/    ArxivID, LaTeXMLParser (arXiv HTML/ar5iv), ArxivHTMLImporter (fetch+figures+metadata), PDFImporter (구조 폴백),
                PDFFigureExtractor, PDFTextLocator (NormalizedText)
  Web/          웹 페이지 모드: WebPageIndex (web.json), WebPageSession (화면 밖 WKWebView), WebPageImporter. 페이지 스크립트는 Reader/webpage.js
  Layout/       레이아웃 유지 모드: LayoutModel (layout.json / layout-index.json), LayoutExtractor (줄→블록→단위, 역할 분류),
                TranslatedPDFRenderer (translated.pdf + 문장 좌표 색인), LaTeXPlainText (⟦m⟧ → 유니코드 수식 텍스트)
  Text/         SentenceSplitter (NLTokenizer + 약어 보정), TextNormalizer, MathPlaceholder (⟦m12⟧)
  Translation/  TranslationProvider, ClaudeCLIProvider, CodexCLIProvider, CLIRunner/CLILocator,
                TranslationPrompt (version!), AlignmentValidator, Batcher, TranslationRunner (actor, 재개 가능)
  Vault/        VaultExporter (11_Translations/<slug>/, 번역.md, inbox 노트), MarkdownRenderer
  Util/         Hashing, ReaderBundle (reader 설치·preview.html)
  Reader/       reader.html / reader.css / reader.js / katex/   <- 리소스. Swift 파일을 두면 안 됨
Sources/paperlens-cli/   검증용 CLI
Sources/PaperLens/       SwiftUI 앱: AppStore(상태·흐름), ReaderController(WKWebView 브리지), ContentView, LibrarySidebar,
                         PDFPanel, LayoutPDFView (원본·번역 PDF 대조, 클릭·hover 연결), WebPageView (원본 웹 페이지 위 번역), SettingsView, AppSettings
Tests/PaperLensCoreTests/  Fixtures/ 에 arXiv·ar5iv HTML 샘플
fixtures/                reader 미리보기용 샘플 데이터 (preview.html)
macos/                   Info.plist, 아이콘
```

## 핵심 규칙 (바꾸면 안 되는 계약)

- 번역 가능한 모든 것(제목·초록·섹션 제목·본문·캡션·목록 항목)은 `Paragraph { id, sentences[] }`. 문장 id는 `p{n}-s{k}`.
- 문장 대응은 번역 결과에 들어 있다: 번역 문장마다 `src: [원문 문장 id]`. `AlignmentValidator`가 검증하고, 실패 시 `alignment: paragraph`로 degrade. 웹 reader에서는 좌표 기반 hover를 만들지 않는다.
- 레이아웃 유지 모드(`paper.meta.layoutPath`): `layout.json`의 단위(`LayoutUnit`) 하나 = `Paragraph` 하나 (id 동일). 번역은 같은 파이프라인을 그대로 쓴다. 번역 PDF를 그릴 때 문장 좌표를 `layout-index.json`에 적고(원본 쪽은 PDFKit 선택 영역, 번역 쪽은 CoreText 줄), 앱의 클릭·hover는 이 색인만 본다. 좌표는 전부 PDFKit 페이지 공간(mediaBox, 원점 왼쪽 아래).
- 번역 PDF의 번역되지 않은 블록(표·수식·참고문헌·그림 글자·저자)은 원본 그대로 남긴다. 덮개 아래에 원문 텍스트 레이어가 남아 있으므로 번역 PDF에서 PDFKit 텍스트 검색은 쓰지 않는다.
- 인라인 수식은 `⟦m12⟧` 자리표시자 + `paper.inlineMath`. 번역 프롬프트는 자리표시자를 그대로 복사하게 한다.
- 캐시 키는 문단 원문 sha256 + `TranslationPrompt.version`. 프롬프트를 바꾸면 version을 올린다.
- `translation.json` 하나가 정본. reader.js와 Swift가 같은 JSON을 읽는다. 필드를 추가할 때는 옵션으로, 둘 다 고친다.
- Claude CLI는 `--bare`를 쓰지 않는다 (keychain 인증을 건너뛰어 실패). 대신 `--system-prompt` + `--tools ""` + 빈 작업 디렉토리.
- 앱은 App Sandbox 없음 (CLI 자식 프로세스 + `~/.claude`, `~/.codex` 인증 필요). App Store 배포 없음.
- GUI 앱은 셸 PATH를 못 받는다. CLI 경로는 `CLILocator`로 탐지한다.

## 작업 규칙

- 한국어 기본. 코드 주석은 짧은 영어.
- 새 의존성은 구현 계획 문서에 적고 나서 추가 (현재 SwiftSoup 하나).
- 코드 변경 후 `swift build` + `swift test`. 파이프라인 변경은 `paperlens-cli`로 실제 논문에 돌려 확인.
- 웹 페이지 모드(`paper.source == .web`, `paper.meta.webIndexPath`): 페이지 스크립트 `Reader/webpage.js`가 번역 단위(인라인 요소만 가진 블록, 블록 사이의 인라인 run)를 찾고, 인라인 요소를 `⟦mN⟧`으로 바꾼 원문(`key`)을 만든다. 통째로 두는 요소(수식·code·sup·img·br)는 토큰 1개, 글자를 가진 서식 요소(a·strong·span)는 여는 토큰과 닫는 토큰 한 쌍이다. 번호는 단위 안에서만 센다. `web.json`(`WebPageIndex`)이 `key` ↔ 문단 id를 적고, 적용할 때는 페이지에서 같은 `key`를 가진 단위를 찾아 원래 인라인 요소를 재사용해 다시 채운다 (id가 아니라 원문 글자로 맞추므로 새로고침·재렌더에도 다시 붙는다). `white-space: pre` 글자, 참고문헌 절, 라틴 문자가 아닌 글, 숫자·기호뿐인 칸은 건너뛴다. 프롬프트는 그대로다 (`⟦mN⟧` 규칙 재사용, 검증기가 토큰 집합을 확인).
- 웹 나란히 대조: 원문 쪽 페이지에도 같은 스크립트로 "원문 문장"을 채워 넣는다(`sourcesJSON`). 두 페이지는 `data-pl-id`(문단 id)와 `sids`(원문 문장 번호)로 문장을 맞추고, 스크립트가 `webkit.messageHandlers.paperlens`로 보낸 메시지를 `WebPaneLink`가 반대쪽 `receive()`로 넘긴다. 점검은 `web-pair <dir>`, 앱 안 경로는 `PAPERLENS_ROOT` + `PAPERLENS_MODE=compare` + `PAPERLENS_PROBE=1`로 띄워 stderr의 probe 줄을 본다. 앱을 시험할 때는 반드시 `PAPERLENS_ROOT`로 임시 라이브러리를 쓴다. 설정을 바꾸는 시험은 `PAPERLENS_DEFAULTS_SUITE=<이름>`으로 실제 설정과 분리한다. 처음 설정 창은 `PAPERLENS_SETUP_PROBE=vault|none`으로 띄운 뒤 자동으로 "시작"을 누르고 stderr의 PLSETUP 줄로 확인한다.
- 웹 페이지 모드를 고치면 `web-import <url> --list`로 단위 목록을, `web-shot <dir> --check --y Y1,Y2`로 번역을 입힌 화면(PNG)·원문 복원(DOM 비교)·hover를 확인한다. 페이지가 스스로 바꾸는 영역(애니메이션 캔버스 등)은 비교에서 다르게 나오는 것이 정상이다.
- 레이아웃 추출을 바꾸면 `layout-debug <dir> --page N -o page.png`로 블록 상자(역할별 색)를, `render-pdf --debug` + `pdf-png`로 번역 PDF 페이지를 눈으로 확인한다. 추출 규칙은 2단 ACL 리뷰 원고(여백 줄번호)·ICML 2단·NeurIPS 1단에서 확인했다.
- 사용자 vault는 테스트에 쓰지 않는다. `export-vault`는 임시 vault 디렉토리에 먼저.
- 의미 있는 변경은 `PROJECT_UPDATES.md` 맨 위에 날짜별로 기록.
