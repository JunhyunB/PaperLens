# PaperLens v2

네이티브 macOS 앱. arXiv 논문을 한국어로 번역해 읽고, 문장 단위로 원문과 대조하며, 결과를 Obsidian vault의 논문 워크플로우(`10_INBOX/`)에 올린다.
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
  Importers/    ArxivID, LaTeXMLParser (arXiv HTML/ar5iv), ArxivHTMLImporter (fetch+figures+metadata), PDFImporter (폴백)
  Text/         SentenceSplitter (NLTokenizer + 약어 보정), TextNormalizer, MathPlaceholder (⟦m12⟧)
  Translation/  TranslationProvider, ClaudeCLIProvider, CodexCLIProvider, CLIRunner/CLILocator,
                TranslationPrompt (version!), AlignmentValidator, Batcher, TranslationRunner (actor, 재개 가능)
  Vault/        VaultExporter (11_Translations/<slug>/, 번역.md, inbox 노트), MarkdownRenderer
  Util/         Hashing, ReaderBundle (reader 설치·preview.html)
  Reader/       reader.html / reader.css / reader.js / katex/   <- 리소스. Swift 파일을 두면 안 됨
Sources/paperlens-cli/   검증용 CLI
Sources/PaperLens/       SwiftUI 앱: AppStore(상태·흐름), ReaderController(WKWebView 브리지), ContentView, LibrarySidebar,
                         PDFPanel, SettingsView, AppSettings
Tests/PaperLensCoreTests/  Fixtures/ 에 arXiv·ar5iv HTML 샘플
fixtures/                reader 미리보기용 샘플 데이터 (preview.html)
macos/                   Info.plist, 아이콘
```

## 핵심 규칙 (바꾸면 안 되는 계약)

- 번역 가능한 모든 것(제목·초록·섹션 제목·본문·캡션·목록 항목)은 `Paragraph { id, sentences[] }`. 문장 id는 `p{n}-s{k}`.
- 문장 대응은 번역 결과에 들어 있다: 번역 문장마다 `src: [원문 문장 id]`. `AlignmentValidator`가 검증하고, 실패 시 `alignment: paragraph`로 degrade. 좌표 기반 hover는 만들지 않는다.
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
- 사용자 vault는 테스트에 쓰지 않는다. `export-vault`는 임시 vault 디렉토리에 먼저.
- 의미 있는 변경은 `PROJECT_UPDATES.md` 맨 위에 날짜별로 기록.
