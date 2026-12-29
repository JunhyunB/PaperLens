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
  Model/        Paper, Section, Block, Paragraph, Sentence / Translation, PaperDocument (translation.json), PaperFigures (그림 뷰어에 넘길 것만 추리기, 웹 페이지·레이아웃 PDF의 그림 목록을 뷰어용 논문으로 바꾸기, 저장할 파일 이름)
  Importers/    ArxivID, LaTeXMLParser (arXiv HTML/ar5iv), ArxivHTMLImporter (fetch+figures+metadata), ImageFetcher (그림 받기·다시 시도), PDFImporter (구조 폴백),
                PDFFigureExtractor, PDFTextLocator (NormalizedText)
  Web/          웹 페이지 모드: WebPageIndex (web.json), WebPageSession (화면 밖 WKWebView), WebPageImporter. 페이지 스크립트는 Reader/webpage.js
  Layout/       레이아웃 유지 모드: LayoutModel (layout.json / layout-index.json), LayoutFigures (설명 글로 그림 자리를 찾아 PDF로 오려 내기), LayoutExtractor (줄→블록→단위, 역할 분류),
                TranslatedPDFRenderer (translated.pdf + 문장 좌표와 줄마다 글자 위치 색인), LayoutWords (고른 글자를 두 PDF에서 읽고 다시 찾기), LaTeXPlainText (⟦m⟧ → 유니코드 수식 텍스트)
  Text/         SentenceSplitter (NLTokenizer + 약어 보정), TextNormalizer, MathPlaceholder (⟦m12⟧)
  Translation/  TranslationProvider, ClaudeCLIProvider, CodexCLIProvider, CLIRunner/CLILocator,
                TranslationPrompt (version!), AlignmentValidator, Batcher, TranslationRunner (actor, 재개 가능),
                ModelCatalog (설치된 CLI에 모델 목록을 물어봄)
  Library/      LibraryEntry (library.json, 앱만 쓴다), LibraryFolders (folders.json: 사이드바의 폴더와 논문 순서, 한 단계),
                RequestBox (requests/: `paperlens` 명령과 앱이 주고받는 요청·결과 파일),
                PaperSearch (모든 논문에서 찾기: 내용과 제목을 따로 답한다. 글을 소문자 바이트로 펴 두고 memmem으로 찾는다)
  Notes/        PaperNotes (논문 폴더의 notes.json: 메모, 질문 대화, 문장 위치 NoteAnchor, 고른 글자 NotePiece, 다시 읽은 뒤 reanchor, 표시 Mark), Bookmark ("여기까지 읽음": 마지막으로 읽은 문단, 비율·절 이름은 ReadingOrder가 잰다)
  Accounts/     CLIAccount (Claude·GPT·Gemini 로그인: 각 CLI의 login 명령 실행과 상태 확인, 로그인 없음 판별 looksSignedOut)
  Ask/          AskAgent (claude / codex / agy CLI 호출과 출력 해석, 회사 로고), AskRunner, AskPrompt, AnswerText (메모로 저장한 답을 SwiftUI로 보여 줄 글로)
  Vault/        VaultExporter (11_Translations/<slug>/, 번역.md, inbox 노트), MarkdownRenderer
  Util/         Hashing, ReaderBundle (reader 설치·preview.html)
  Reader/       reader.html / reader.css / reader.js / marks.js (고른 글자 찾기와 칠하기, 형광펜 띠와 연필 밑줄, webpage.js와 같이 씀) / fonts/ (PL Serif KR = Noto Serif KR, OFL) / katex/, viewer.html / viewer.css / viewer.js (그림 뷰어), drawing.css (TikZ 그림 속 글자, 둘이 같이 씀)   <- 리소스. Swift 파일을 두면 안 됨
Sources/paperlens-cli/   검증용 CLI
Sources/paperlens-command/  사용자·에이전트용 터미널 명령 `paperlens` (add, list). 앱 안 Contents/Helpers/paperlens로 들어간다
agent/paperlens/SKILL.md 에이전트가 읽는 `paperlens` 사용법 (scripts/install_command.sh가 ~/.claude, ~/.codex에 연결)
Sources/PaperLens/       SwiftUI 앱: AppStore(상태·흐름), ReaderController(WKWebView 브리지), ContentView (창 배치·위 막대), LibrarySidebar,
                         Theme (색 `PL`·버튼·탭·카드. 색을 바꾸면 reader.css의 --pl-*도 같이), WindowChrome (종이와 탭 도형, 창 버튼 위치, 폭 조절),
                         PDFPanel, LayoutPDFView (원본·번역 PDF 대조, 클릭·hover 연결), WebPageView (원본 웹 페이지 위 번역), SettingsView, AppSettings,
                         SidebarOutline (폴더 접기·끌어 옮기기, NSOutlineView), LibrarySearch (왼쪽 위 검색 칸과 결과 목록), NotesController (메모·질문 흐름, AppStore 확장),
                         NotesPanel (오른쪽 패널), ModelLists (모델 목록 갱신 시점·보관, 모델 고르는 메뉴), AskChoice (질문 칸 아래의 버튼과 모델·effort 카드), ChatPage (질문과 답을 그리는 페이지, `Reader/chat.js`), Waiting (한도·혼잡으로 기다리는 표시, "실패 이유"), CommandInbox (`paperlens` 명령의 요청 처리), MissingImages (빠진 그림 나중에 받기), FigureViewer (그림 뷰어: 창을 덮는 층, 따로 띄운 창, 복사·저장, 그림 파일 만들기), PagePictures (웹 페이지와 레이아웃 PDF의 그림을 뷰어가 달라고 할 때 만들기), WordMark (PDF 위의 형광펜 색과 두 쪽 사이 그림자, 띠 모양은 Core의 `Notes/MarkBand`), SelectionPencil (PDF에서 고른 글의 연필 밑줄), DebugHooks (PAPERLENS_UI_PROBE: 사람 없이 화면 확인)
Tests/PaperLensCoreTests/  Fixtures/ 에 arXiv·ar5iv HTML 샘플
fixtures/                reader 미리보기용 샘플 데이터 (preview.html)
macos/                   Info.plist, 아이콘
docs/readme/             README의 그림 (draw.py가 그린다. 글자는 윤곽선이라 고치려면 다시 그려야 한다)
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
- 번역 호출은 전부 `CallQueue` 하나를 거친다(앱의 `AppStore.calls`, 모두 합쳐 `callLimit`개). 실패의 뜻은 `CallTrouble.error`가 정한다: 한도(`limitReached`)와 혼잡·연결 문제(`busy`)는 줄 전체가 기다렸다가 같은 호출을 다시 하므로 문단이 실패로 남지 않는다. 다른 이유는 한 번 더 해 보고 `errorDetail`에 적으며, 묶음 5개가 연달아 실패하면 그 논문을 멈추고 나머지는 번역 전으로 둔다.
- `CallTrouble`에는 CLI의 오류 문구만 넘긴다. Codex는 실패할 때 프롬프트(논문 글)까지 stderr에 찍으므로 마지막 `ERROR:` 줄만 읽는다.
- 막히는 파이프 입출력은 전용 스레드(`CLIRunner.onOwnThread`)에서 한다. GCD 스레드는 64개까지라 호출이 많으면 원문이 늦게 들어가고, Claude CLI는 3초 안에 글이 오지 않으면 바로 실패한다.
- 모델 이름과 reasoning 단계를 코드에 목록으로 적지 않는다. `ModelCatalog.read`가 CLI에 묻는다: Claude는 `initialize` 제어 요청(stream-json, 메시지를 보내지 않아 사용량 없음), Codex는 `codex debug models`(안 되면 `models_cache.json`), Antigravity는 `agy models`. 목록에 없는 이름도 고르면 그대로 보낸다. effort 단계도 모델마다 CLI가 알려 준 것만 보여 주고, 없는 모델(Haiku 4.5 등)에는 "이 모델에는 없습니다"라고 쓴다. Antigravity는 단계마다 모델 이름이 따로라서(`gemini-4-neon-high`) `ModelOption.family`·`level`로 묶어 보여 주고, 보낼 때는 그 이름을 그대로 쓴다. 질문의 모델·effort는 번역 모델과 따로다.
- 검색 칸은 SwiftUI `TextField`가 아니라 `LiveField`(NSTextField)다. SwiftUI와 `controlTextDidChange`는 조합 중인 한글을 알려 주지 않으므로 편집기의 `NSTextStorage` 알림을 듣는다. `textDidEndEditing`은 커서가 남아 있어도 온다(빈 칸의 안내 문구를 바꿀 때, `selectText`를 부를 때). 그래서 `currentEditor()`가 없을 때만 끝난 것으로 본다.
- 본문으로 가는 번호(`webJump`, `layoutJump`, `pdfJump`)는 `AppStore.nextJump()`에서만 받는다. 되풀이되면 화면이 새 이동을 무시한다. 논문을 바꾸면 셋 다 비운다.
- 그림 뷰어(`viewer.js`)는 pointer 이벤트가 아니라 mouse 이벤트를 쓴다. 오른쪽 클릭 메뉴가 버튼 뗌을 가져가면 WebKit이 다음 클릭의 pointerdown을 보내지 않는다. 확대는 손짓 중에만 CSS transform이고 끝나면 실제 크기로 다시 놓는다(SVG가 흐려지지 않게). 막대의 단추 자리는 오른쪽 끝에서 잰 폭으로 앱에 알린다. 왼쪽에서 재면 창 폭이 바뀌는 순간 창을 끄는 영역이 단추를 덮는다.
- 뷰어는 그림 파일만 안다. arXiv 논문과 구조 PDF는 논문 폴더의 파일을 바로 쓰고, 웹 페이지(`WebPictures`)와 레이아웃 PDF(`LayoutPictures`)는 `PictureSupply`가 필요할 때 만든다. 뷰어가 `need`로 달라고 하면 만들어 `Viewer.arrived`로 알린다. 파일은 `<서재>/viewer/<UUID>/`에 쓰고 앱을 켤 때마다 통째로 지운다. 논문 폴더에는 아무것도 쓰지 않는다.
- 웹 페이지의 그림은 페이지가 그 클릭에 반응하지 않을 때만 연다. 누른 뒤 90ms 동안 페이지가 바뀌었거나, 링크·단추이거나, 페이지가 정한 커서가 있으면 열지 않는다(사이트의 동작이 먼저다). 그런 그림은 오른쪽 클릭 메뉴의 "그림 크게 보기"로 연다. 그림 파일은 앱이 직접 받고(http(s)와 data:만), 페이지가 그린 그림은 `WKWebView.pdf`로 지금 모습을 그대로 뜬다. 뜨는 동안 떠 있는 요소와 말풍선은 숨긴다(`pictureRect`, `pictureDone`).
- 레이아웃 PDF의 그림 자리 규칙(`LayoutFigures`)을 바꾸면 `paperlens-cli layout-figures <논문 폴더> -o <폴더>`로 오려 낸 그림을 모두 눈으로 본다. 본문 줄, 머리글, 옆 단 글자가 섞이기 쉽다.
- SVG 그림의 복사·PNG·PDF는 화면 밖 웹 페이지로 그린다(`FigureRender`). AppKit으로 SVG를 읽으면 TikZ 그림의 글자가 사라진다.
- 책갈피는 문단 id로 `notes.json`에 남고(`PaperNotes.bookmark`), 화면마다 따로 그린다. 읽기 화면은 줄 사이에 끼운 요소, 웹 페이지는 `<body>` 밖에 얹은 층(사이트의 글을 건드리지 않게), 레이아웃 PDF는 `.stamp` 주석이다(`.highlight`는 `draw`를 부르지 않는다). 웹에서 자리를 내는 여백(`data-pl-room`)은 실제로 늘어난 높이를 재어 뺀다. 사이트마다 원래 여백이 달라 정해 둔 값을 빼면 선이 글과 겹친다.
- SwiftUI는 메뉴를 열 때만 항목의 켜짐·꺼짐을 고친다. 그래서 ⌘ 키를 누를 때마다 `keepShortcutsCurrent()`(PaperLensApp)가 메뉴를 먼저 새로 고친다. 이것을 빼면 앱을 켠 뒤 메뉴를 한 번 열기 전까지 ⌘F 같은 단축키가 듣지 않는다.
- 메모와 질문은 고른 글자만 칠한다. 문장 전체를 칠하지 않는다. `NotePiece`(문단 id, 고른 쪽 `ko`/`src`, 글자, 바로 앞 24자)를 `notes.json`에 적고, 화면마다 공백과 붙임표를 뺀 글자로 다시 찾는다. 찾는 규칙은 `marks.js`의 `find`와 `NotePiece.find`가 같아야 한다(`PaperNotesTests`가 둘을 견준다). 고르지 않은 언어 쪽 문장은 칠하지 않고, 고른 글자가 화면에 없을 때만(번역만 보기, 다시 번역된 뒤) 그 문장에 점선을 긋는다. 0.0.5까지의 메모는 `pieces`가 없으므로 `quote`를 양쪽에서 찾는다.
- 번역 PDF에서 고른 글자는 PDFKit에 묻지 않는다(덮개 아래 원문이 섞여 나온다). 그릴 때 적어 둔 `Target.lines`(줄의 글자와 x 좌표)로 읽는다. 이 색인이 없는 번역 PDF는 논문을 열 때 다시 그린다(`TranslatedPDFRenderer.version`).
- 형광펜과 연필 밑줄은 세 곳에서 그린다. 읽기 화면은 `.pl-text` 안에 글자 뒤로 까는 SVG(`bands`, 줄이 바뀌면 `ResizeObserver`가 다시 그린다), 웹 페이지는 글자의 배경색(사이트의 배경에 가려져서 뒤에 깔 수 없다), PDF는 주석(`WordMark` + `MarkBand`)이다. 겹치면 메모가 위쪽 절반, 질문이 아래쪽 절반이다. 여는 순서(`next`와 `PaperNotes.Mark.next`)는 테스트가 견준다.
- 연필 밑줄은 시스템의 선택 색을 투명하게 하고 그 대신 긋는다(`pencil`, `SelectionPencil`). `<html>`에 `pl-native`가 있으면 원래 색으로 돌아간다. 찾기는 선택을 빌려 쓰므로 `Finder`가 먼저 `searching()`을 부른다. 번역 PDF에는 원문 글자가 숨어 있어 PDFKit이 고른 줄을 그대로 쓰면 밑줄이 겹친다. 끌기의 두 끝점으로 `LayoutRenderIndex`에서 다시 찾는다.
- PDF 주석은 페이지와 곱하기로 섞이지 않는다. 불투명하게 칠하면 글자가 가려지므로 `WordMark.Look.coat`가 흰 종이에서 같은 색이 나오는 가장 옅은 칠을 구한다.
- 색은 넷이다: 마우스가 가리킨 문장은 파랑, 메모는 살구색(노란 형광은 눈이 아프고 모래색은 탁하다고 해서 사용자가 골랐다), 질문은 연보라, 책갈피는 빨강. 끌어서 고르는 글은 칠하지 않고 청회색 연필 밑줄을 긋는다. 파란색은 짝을 보여 주는 것이라 두 언어가 다 보일 때만 칠한다(대조, 원문을 펼친 문단). 번역만 볼 때는 칠하지 않는다. `reader.css`, `webpage.js`, `Theme.swift`, `WordMark.swift`를 같이 바꾼다.
- 대조 화면은 창 높이만큼 긴 두 쪽과 가운데 고정된 그림자(`.pl-sheet`)다. 수식, 그림, 코드, 표는 양쪽에 다 놓는다(`.pl-pair`). 폭이 모자란 수식은 70%까지 줄이고, 그래도 넘치면 두 쪽에 걸쳐 놓는다(`fitPairs`, `.pl-wide`).
- 창이나 패널 폭이 바뀌면 줄이 다시 나뉜다. `reader.js`와 `webpage.js`의 `keepPlace`가 읽던 문장이나 방금 누른 글자를 같은 높이에 둔다.
- GUI 앱은 셸 PATH를 못 받는다. CLI 경로는 `CLILocator`로 탐지한다.

## 작업 규칙

- 한국어 기본. 코드 주석은 짧은 영어.
- 새 의존성은 구현 계획 문서에 적고 나서 추가 (현재 SwiftSoup 하나).
- 코드 변경 후 `swift build` + `swift test`. 파이프라인 변경은 `paperlens-cli`로 실제 논문에 돌려 확인.
- 웹 페이지 모드(`paper.source == .web`, `paper.meta.webIndexPath`): 페이지 스크립트 `Reader/webpage.js`가 번역 단위(인라인 요소만 가진 블록, 블록 사이의 인라인 run)를 찾고, 인라인 요소를 `⟦mN⟧`으로 바꾼 원문(`key`)을 만든다. 통째로 두는 요소(수식·code·sup·img·br)는 토큰 1개, 글자를 가진 서식 요소(a·strong·span)는 여는 토큰과 닫는 토큰 한 쌍이다. 번호는 단위 안에서만 센다. `web.json`(`WebPageIndex`)이 `key` ↔ 문단 id를 적고, 적용할 때는 페이지에서 같은 `key`를 가진 단위를 찾아 원래 인라인 요소를 재사용해 다시 채운다 (id가 아니라 원문 글자로 맞추므로 새로고침·재렌더에도 다시 붙는다). `white-space: pre` 글자, 참고문헌 절, 라틴 문자가 아닌 글, 숫자·기호뿐인 칸은 건너뛴다. 프롬프트는 그대로다 (`⟦mN⟧` 규칙 재사용, 검증기가 토큰 집합을 확인).
- 웹 나란히 대조: 원문 쪽 페이지에도 같은 스크립트로 "원문 문장"을 채워 넣는다(`sourcesJSON`). 두 페이지는 `data-pl-id`(문단 id)와 `sids`(원문 문장 번호)로 문장을 맞추고, 스크립트가 `webkit.messageHandlers.paperlens`로 보낸 메시지를 `WebPaneLink`가 반대쪽 `receive()`로 넘긴다. 점검은 `web-pair <dir>`, 앱 안 경로는 `PAPERLENS_ROOT` + `PAPERLENS_MODE=compare` + `PAPERLENS_PROBE=1`로 띄워 stderr의 probe 줄을 본다. 앱을 시험할 때는 반드시 `PAPERLENS_ROOT`로 임시 라이브러리를 쓴다. 설정을 바꾸는 시험은 `PAPERLENS_DEFAULTS_SUITE=<이름>`으로 실제 설정과 분리한다. 처음 설정 창은 `PAPERLENS_SETUP_PROBE=vault|none`으로 띄운 뒤 자동으로 "시작"을 누르고 stderr의 PLSETUP 줄로 확인한다.
- 웹 페이지 모드를 고치면 `web-import <url> --list`로 단위 목록을, `web-shot <dir> --check --y Y1,Y2`로 번역을 입힌 화면(PNG)·원문 복원(DOM 비교)·hover를 확인한다. 페이지가 스스로 바꾸는 영역(애니메이션 캔버스 등)은 비교에서 다르게 나오는 것이 정상이다.
- 레이아웃 추출을 바꾸면 `layout-debug <dir> --page N -o page.png`로 블록 상자(역할별 색)를, `render-pdf --debug` + `pdf-png`로 번역 PDF 페이지를 눈으로 확인한다. 추출 규칙은 2단 ACL 리뷰 원고(여백 줄번호)·ICML 2단·NeurIPS 1단에서 확인했다.
- 검색을 고치면 `paperlens-cli search <라이브러리> "낱말"`로 결과와 시간을 보고, `PAPERLENS_UI_SEARCH=1`(+ `PAPERLENS_UI_PROBE=<폴더>`, 라이브러리 사본은 `PAPERLENS_ROOT`, 설정은 `PAPERLENS_DEFAULTS_SUITE`)로 앱을 띄워 `search.txt`와 그림을 본다. 한글 조합, 화살표, 탭, 문장 위치를 차례로 해 본다.
- 그림 뷰어를 고치면 `PAPERLENS_UI_FIGURES=1`(+ `PAPERLENS_UI_PROBE=<폴더>`, `PAPERLENS_UI_PICK=<논문 id>`, `PAPERLENS_UI_THEME`, `PAPERLENS_UI_DRAWINGS=<개수>`)로 띄워 `figures.txt`와 그림을 본다. 실행 파일을 바로 띄우면 앞으로 나오지 못해 클릭과 키가 사라지므로, 다른 bundle id의 .app으로 감싸 `open -n -W --env ...`로 연다(리소스 bundle도 Contents/Resources에 복사). 도는 동안 다른 앱을 누르면 클릭이 사라진다. `open -g`와 `PAPERLENS_UI_QUIET=1`로 열면 앞으로 나오지 않고 이벤트를 뷰에 바로 보내므로 사람이 쓰는 중에도 시험할 수 있다. 웹 페이지와 레이아웃 PDF는 `PAPERLENS_UI_PICTURE=<몇 번째>`, `PAPERLENS_UI_SIDE=<0|1>`, `PAPERLENS_UI_MODE`로 누를 그림을 고른다.
- 책갈피를 고치면 `PAPERLENS_UI_BOOKMARK=1`(+ `PAPERLENS_UI_PROBE=<폴더>`, `PAPERLENS_UI_PICK=<논문 id>`)로 띄워 `bookmark.txt`와 그림을 본다. arXiv 논문, 두 단 PDF, 웹 페이지를 모두 본다. 가려진 창에서는 `requestAnimationFrame`, 부드러운 스크롤, `ResizeObserver`가 멈추므로 화면 사진을 한 장 먼저 찍어 그리게 한다.
- 질문의 답은 모델에게 맡긴다. `AskPrompt.system`에 길이나 형식 제한을 넣지 않는다(사용자가 연구에 쓰므로 모델의 답을 그대로 받기로 정했다). 남기는 것은 "아는 것과 추측을 구분", "용어를 풀어 쓰고 지어낸 말로 줄이지 않기", 글 속 지시를 따르지 않기뿐이다.
- Codex는 `--ignore-user-config`를 줘도 `~/.codex/AGENTS.md`를 읽는다. 질문용 폴더의 `AGENTS.md`(`AskPrompt.codexFolderRules`)와 `model_instructions_file`을 빼면 막연한 질문에 답 대신 인터뷰를 시작한다.
- 답을 그리는 `chat.js`를 고치면 답 속의 글은 믿지 않는다: HTML은 글자로, 그림은 막고, 링크는 http(s)와 mailto만. 앱이 보내는 대화는 열쇠 순서를 고정한 JSON이어야 한다(바뀐 말만 다시 그리므로, 순서가 흔들리면 고른 글이 풀린다).
- 회사 로고(`Logos/`)는 배포된 원본을 쓰고 모양과 색을 바꾸지 않는다. 받은 곳을 `Logos/README.md`에 적는다.
- 질문의 모델·effort 카드를 고치면 `PAPERLENS_UI_ASKCHOICE=<가짜 claude>`(+ `PAPERLENS_UI_PROBE`)로 띄워 `ask.txt`(목록, 고른 결과)와 그림을 본다. 가짜 claude는 받은 인자를 적어 두게 만든다. 답 화면을 고치면 `PAPERLENS_UI_CHAT=<긴 답을 조금씩 보내는 가짜 claude>`로 띄워 `chat.txt`와 그림을 본다.
- 메모·질문의 색을 고치면 `PAPERLENS_UI_MARKS=1`(+ `PAPERLENS_UI_PROBE=<폴더>`, `PAPERLENS_UI_PICK=<논문 id>`, `PAPERLENS_UI_THEME`, `PAPERLENS_UI_FONT`, 한 가지만 하려면 `PAPERLENS_UI_DO=right|click|overlap`)로 띄워 `marks.txt`와 그림을 본다. 글을 끌어 고르고, 메모를 만들고, 다시 열고, 색칠된 글자를 누르는 것까지 한다. arXiv 논문, 레이아웃 PDF, 웹 페이지를 모두 본다. 실행 파일을 바로 띄워도 되고 창은 뒤에 남는다.
- 시험용 설정(`PAPERLENS_DEFAULTS_SUITE`)이 비어 있으면 `vaultPath` 기본값이 Obsidian이 마지막으로 연 진짜 vault다. vault에 쓰는 흐름을 시험할 때는 `paperlens.settings`에 임시 `vaultPath`를 먼저 넣는다.
- 사용자 vault는 테스트에 쓰지 않는다. `export-vault`는 임시 vault 디렉토리에 먼저.
- 의미 있는 변경은 `PROJECT_UPDATES.md` 맨 위에 날짜별로 기록.
