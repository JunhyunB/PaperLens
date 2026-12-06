# Project Updates

이 문서는 PaperLens의 의미 있는 변경 사항과 개선 사항을 날짜별로 기록한다.
최신 항목이 위에 오도록 유지한다.

## 2026-12-06

### Implemented Updates
- 앱 안 업데이트(`UpdateChecker.swift`): 알림의 "지금 업데이트"가 릴리스의 `PaperLens.dmg`를 받아(GitHub API asset, gh 토큰) 임시 폴더에 마운트하고, 안의 앱을 꺼내 bundle id·버전·서명을 확인한 뒤, 앱 종료를 기다리는 셸 스크립트가 실행 중인 앱 묶음을 새것으로 바꾸고 다시 연다. 교체가 실패하면 이전 앱을 되돌린다. 실패 시 DMG 직접 받기로 안내.
- 시트가 열려 있으면 `NSApp.terminate`가 막혀서, 3초 뒤 `exit(0)`으로 끝낸다.
- 시험용: `PAPERLENS_UPDATE_AUTO=1`(묻지 않고 설치), `PAPERLENS_UPDATE_NO_RELAUNCH=1`(다시 열지 않음). 앱 사본을 임시 폴더에 두고 `PAPERLENS_VERSION=2.0.0`으로 띄워 확인한다.

### Open Notes
- 변경분만 받는 방식은 아니다. 앱 전체(약 6MB)를 받아 바꾼다.
- Applications가 아닌 곳(받은 DMG 안, 다운로드 폴더에서 바로 실행)에서는 macOS가 앱을 임시 위치로 옮겨 실행하므로 업데이트를 거절하고 옮기라고 안내한다.

## 2026-12-04

### Implemented Updates
- 처음 실행 설정 창(`SetupView.swift`): 번역 엔진과 상태, 번역본을 둘 곳(Obsidian vault 또는 "Obsidian 안 씀"), vault 안 폴더 이름(새 논문 노트, 번역본, 읽은 논문 노트)과 노트 템플릿. Obsidian의 `obsidian.json`에서 vault 목록을 읽어 고를 수 있다. 메뉴 PaperLens > "처음 설정 다시 열기...".
- 폴더 이름과 템플릿 경로가 설정(`AppSettings`)으로 옮겨져 `VaultConfig`에 들어간다. 템플릿을 비우면 기본 템플릿, 절대 경로도 허용.
- 설정 불러오기를 "저장된 값을 기본값 위에 덮기"로 바꿨다. 예전에는 새 항목이 생기면 디코딩이 실패해 모든 설정이 기본값으로 돌아갈 수 있었다. 이전 버전 설정이 있으면 처음 설정 창을 띄우지 않는다.
- 시험용: `PAPERLENS_DEFAULTS_SUITE`(설정 분리), `PAPERLENS_SETUP=1`(창 강제), `PAPERLENS_SETUP_PROBE`.

## 2026-12-03

### Implemented Updates
- 배포: `scripts/make_dmg.sh`(DMG), `scripts/release.sh <버전> "<바뀐 점>"`(버전 올림, DMG, 커밋·푸시, GitHub 릴리스). README 맨 위 링크는 `releases/latest/download/PaperLens.dmg`.
- 업데이트 알림(`UpdateChecker.swift`): 실행 시(12시간에 한 번) GitHub 최신 릴리스의 태그와 앱 버전을 비교해 새 버전이면 팝업(내려받기 / 나중에 / 이 버전 건너뛰기). 메뉴 PaperLens > 업데이트 확인. 비공개 저장소라 `gh auth token`으로 인증한다.
- 예전 웹 버전의 실행 스크립트 삭제, vault 미설정 시 자동 내보내기 생략.
- DMG 창 꾸미기: 종이 느낌 배경(`scripts/dmg_background.py` → `macos/dmg/`, 1x·2x), 아이콘 128pt 배치, 도구 막대 숨김, 디스크 아이콘. 배치는 빌드 때 Finder 스크립트로 저장한다(처음 한 번 Finder 제어 허용 필요, `DMG_PLAIN=1`이면 생략). Finder 단계가 `.VolumeIcon.icns`를 지우므로 디스크 아이콘은 그 뒤에 넣는다.

### Open Notes
- 앱은 ad-hoc 서명이다. 다른 Mac에서는 첫 실행 때 "그래도 열기"가 필요하다.
- gh 로그인이 없는 사용자는 업데이트 알림을 받지 못한다. 공개 버전 파일을 두면 해결되지만 버전 번호가 공개된다.

## 2026-12-01

### Implemented Updates
- 찾기(⌘F, 다음 ⌘G, 이전 ⇧⌘G, 닫기 esc): 찾기 막대 하나(`FindBar.swift`)가 화면에 보이는 내용에 요청을 보낸다. 읽기 화면과 웹 페이지는 `WKWebView.find`, PDF 대조는 `PDFDocument.findString`으로 찾아 전체 강조 후 차례로 이동한다. 대조 화면에서는 양쪽 칸을 함께 찾는다.

### Open Notes
- 웹 뷰 찾기는 일치 개수를 알려 주지 않는다 (찾음/결과 없음만 표시).
- 원본 PDF 옆 패널(PDF 패널)은 찾기 대상이 아니다.

## 2026-11-30

### Implemented Updates
- 웹 페이지 나란히 대조: 같은 페이지를 두 개 띄워 왼쪽은 번역, 오른쪽은 원문. `WebPaperView` + `WebPaneLink`가 두 페이지 스크립트의 메시지(hover·leave·click·scroll)를 서로 넘긴다.
  - 원문 쪽도 문단을 원문 문장 단위로 다시 채워(`sourcesJSON`) 문장 강조와 스크롤 기준점으로 쓴다. 채운 뒤에도 글자는 원본과 같다.
  - 스크롤은 화면의 고정 높이에 걸린 문단과 그 문단 안 비율을 보내 반대쪽이 같은 문단을 같은 높이에 맞춘다 (길이가 달라도 어긋나지 않음).
  - 문장에 마우스를 올리면 반대쪽의 대응 문장이 강조되고, 클릭하면 반대쪽이 그 문장으로 이동한다. 대응은 원문 문장 번호(`sids`)로 맞춘다.
  - 보기 전환은 번역 / 대조 / 원문.
- 웹 페이지 다시 읽기 (논문 메뉴, ⇧⌘R): 페이지를 다시 열어 단위를 새로 만들고, 글자가 그대로인 문단의 번역은 유지하고 바뀐 문단만 번역한다.
- 읽기 화면(arXiv) 대조: 번역 왼쪽·원문 오른쪽, 제목은 영어 한 줄, 번역→대조 전환 시 번역 칸이 제자리에서 왼쪽으로 옮겨 가고 원문이 그 뒤에서 오른쪽으로 열려 나온다.
- 동시에 여러 글을 번역하면 앱이 죽던 문제 수정: 파이프 입출력을 GCD 스레드로 옮기고(Claude CLI는 stdin을 3초만 기다림) SIGPIPE를 무시한다. 묶음 실패는 NSLog로 남긴다.
- 시험용 환경 변수: `PAPERLENS_ROOT`(임시 라이브러리), `PAPERLENS_ADD`, `PAPERLENS_MODE`, `PAPERLENS_REREAD`, `PAPERLENS_PROBE`. CLI `web-pair`.

### Open Notes
- 앱 창 화면은 캡처 권한이 없어 눈으로 확인하지 못했다. 연동은 `web-pair`와 앱 내 probe 기록으로 확인.
- 창을 반으로 나누면 사이트가 좁은 화면 배치로 바뀔 수 있다.

## 2026-11-11

### Implemented Updates
- 웹 페이지 모드를 추가했다 (`Sources/PaperLensCore/Web/`, `Reader/webpage.js`, 앱 `WebPageView`). arXiv가 아닌 http(s) 링크는 원본 페이지를 웹 뷰에 그대로 띄우고 글자만 제자리에서 한국어로 바꾼다.
  - 페이지 스크립트가 번역 단위를 찾아 원문을 만들고(인라인 요소는 `⟦mN⟧`), 번역을 입힐 때 원래의 인라인 요소(링크·굵은 글씨·수식)를 그대로 재사용한다. 사이트가 화면을 다시 그리면 변경 감지 후 다시 입힌다.
  - 번역 문장 hover 시 문장 강조 + 원문 툴팁, "원문" 보기로 번역 걷어 내기, 페이지 밖으로 나가는 링크는 기본 브라우저로 연다.
  - 재가져오기 때 문단 id가 밀려도 원문 글자가 같은 단위의 번역은 그대로 옮긴다.
  - `.pdf` 링크는 내려받아 기존 PDF 경로로 가져온다.
  - CLI: `web-import`, `web-shot` (`--check`로 원문 복원·hover 확인). 웹 문서는 한 호출에 30단위까지 묶는다.
- Claude CLI 호출에서 extended thinking을 껐다 (`MAX_THINKING_TOKENS=0`). 10문단 묶음 하나가 thinking 28k 토큰으로 300초 제한에 걸리던 문제. 같은 묶음이 25~40초로 끝난다.

### Improvements
- Goodfire "Neurons as an Interpretable Basis" 글에서 확인: 번역 단위 1,269개(22.6만 자), 원문 복원 후 DOM이 번역 전과 일치(사이트 자체 애니메이션 영역 제외).

### Open Notes
- 웹 페이지 모드는 페이지를 매번 사이트에서 불러온다. 오프라인 저장본과 vault 내보내기는 없다.
- 그림·캔버스·SVG 안의 글자는 번역하지 않는다. 폭이 고정된 칸에서는 한국어가 넘칠 수 있다.
- thinking을 끈 번역은 "영어 용어 먼저" 규칙을 덜 지킨다 (한국어(영어) 순서가 섞임). 프롬프트를 바꾸면 버전이 올라가 기존 번역이 전부 다시 돌므로 보류.

## 2026-11-04

### Implemented Updates
- 레이아웃 유지 번역 PDF 모드를 추가했다 (`Sources/PaperLensCore/Layout/`). PDF 파일은 이제 구조를 추측하지 않고 원본의 글 덩어리 위치만 쓴다.
  - `LayoutExtractor`: PDFKit 줄 → 블록(세로 간격·들여쓰기·단·글자 크기 변화로 자름, 같은 줄의 위첨자 조각은 합침, 여백 줄번호는 떼어냄) → 역할(본문·제목·캡션·참고문헌·표·수식·그림 글자·메타) → 단위(단·페이지를 넘어 이어지는 문단은 한 단위). 저자·소속·이메일, "Figure N" 캡션 위/"Table N" 캡션 아래 영역의 글자, 참고문헌, 표 행, 수식 줄은 번역하지 않고 원본 그대로 둔다. 단위 하나가 `Paragraph` 하나라서 번역·수식 복원 파이프라인은 그대로 쓴다.
  - `TranslatedPDFRenderer`: 원본 페이지를 그리고 번역된 단위의 사각형을 덮은 뒤 CoreText로 한국어를 채운다(Apple SD Gothic Neo, 제목은 Bold). 안 들어가면 4%씩 줄이고(최소 62%), 그래도 안 되면 아래 빈 공간으로 늘린다. 수식 사이에 끼어 끊긴 문단은 문장 경계에서 나눠 수식 앞·뒤 자리에 각각 채운다. 인라인 수식 `⟦m⟧`은 `LaTeXPlainText`로 유니코드(그리스 문자·첨자·√·분수)로 바꿔 이탤릭 세리프로 그린다. 덮개 색은 페이지 렌더를 샘플링해 음영 상자를 유지한다.
  - `layout-index.json`: 원문 문장 사각형(PDFKit 선택 영역, 못 찾으면 단위 전체로 근사)과 번역 문장 사각형(CoreText 줄·오프셋)을 적는다. `LayoutRenderIndex`가 양방향 조회(n:m 그룹 확장 포함)를 제공한다.
- 앱: PDF 파일은 기본으로 레이아웃 모드로 들어온다(설정·추가 시트에서 끌 수 있음, ⌘N에 "PDF 파일 선택..."). 번역 중 25초마다, 끝나면 바로 `translated.pdf`를 다시 그리고 "PDF 대조" 모드(⇧⌘L)로 바뀐다. `LayoutPDFView`는 번역 PDF(왼쪽)·원본(오른쪽) 두 PDFView를 두고 hover는 연하게, 클릭은 진하게 상대편 문장을 칠하며 스크롤한다. 사이드바에 "레이아웃" 배지. vault 내보내기에 translated.pdf·layout 파일과 frontmatter `번역PDF:` 링크를 더했다.
- CLI: `layout-import`, `layout-debug`(역할별 색 상자 PNG), `render-pdf [--debug]`, `pdf-png`.
- 테스트: 생성한 2단 PDF로 블록·단위·제목 추출, 가짜 번역으로 렌더·색인 왕복(클릭 좌표 → 문장 id → 반대편) 검증, `LaTeXPlainText`. 총 20개 통과.

### Improvements
- `MathRestorer`의 수식 신호에 ∆를 추가했다.
- `NormalizedText.find(_:after:)`로 같은 문장이 여러 번 나와도 앞에서부터 차례로 찾는다.

### Open Notes
- PDFKit은 글꼴 이름을 모두 "Helvetica"로 보고하므로 굵은 글씨를 알 수 없다. 제목 역할만 Bold로 그린다.
- 번역 PDF에서 덮개 아래 원문 텍스트 레이어가 남는다(검색·복사 시 영어가 잡힘). 앱의 문장 연결은 색인만 쓰므로 영향 없음.
- 레이아웃 모드 논문은 웹 reader에서 섹션 구분 없이 문단 나열로 보인다. 읽기 흐름은 PDF 대조 화면이 담당.

## 2026-11-03

### Implemented Updates
- v2 재작성 시작. Next.js 웹앱은 `legacy-web` 브랜치로 보존하고 main은 SwiftPM 기반 네이티브 macOS 앱으로 교체했다.
- 문서 모델(`Paper`/`Translation`, `translation.json`)과 arXiv HTML(LaTeXML)·ar5iv importer, PDF 폴백 importer를 추가했다.
- 문장 분할(NLTokenizer + 약어 보정)과 인라인 수식 자리표시자(`⟦m12⟧`)를 도입했다.
- Claude CLI / Codex CLI provider, JSON 스키마 구조화 출력, 문장 대응 검증(`AlignmentValidator`), 배치·동시성·재개 가능한 `TranslationRunner`를 추가했다.
- reader.html/css/js(KaTeX 번들)를 추가했다. 번역/대조 모드, `data-group` 기반 양방향 문장 hover, 인라인 SVG 그림, 표·목록·코드 렌더링.
- SwiftUI 앱: 라이브러리 사이드바, WKWebView 읽기 화면과 JS 브리지, PDF 패널(문단 클릭 시 이동), 설정 창.
- vault 내보내기: `11_Translations/<slug>/` + `번역.md` + inbox 템플릿 노트 생성, 기존 노트는 frontmatter만 병합.
- `paperlens-cli` (import/stats/sentences/translate/show/render/export-vault/health/models), `scripts/build_app.sh`.
- PDF 폴백 논문에서 그림·표를 뽑는 `PDFFigureExtractor`를 추가했다. "Figure N."/"Table N." 캡션 위치를 페이지에서 찾아 그 위(그림) 또는 아래(표) 영역을 페이지 렌더(3배)에서 잘라 `figures/figN.png`로 저장하고 캡션 문단을 그림 블록으로 바꾼다. 본문 문단 안에 묻힌 캡션은 먼저 분리하고(참조 "in Table 3."은 제외), 단어 간격이 넓은 줄(표 행·축 눈금)은 본문으로 치지 않으며, 표는 캡션 아래 행 묶음에서 끝낸다. 잘라낸 영역 안의 셀 텍스트와 머리글 문단은 제거한다. PDF 가져오기 시 자동 실행, 논문 메뉴 "PDF 그림·표 추출", CLI `extract-figures`.
- PDF 폴백 논문의 깨진 수식을 복원하는 `MathRestorer`를 추가했다. 수식 잔해가 있는 문단을 골라 현재 엔진에 보내 LaTeX(`$...$`)로 다시 쓰게 하고, 결과를 arXiv HTML과 같은 `⟦m12⟧` 자리표시자로 바꿔 KaTeX로 렌더한다. PDF 가져오기 후 자동 실행(설정으로 끔), 논문 메뉴 "PDF 수식 복원", CLI `restore-math`. 수식 번호 `\tag{n}`은 떼어 "(n)"으로 붙인다.
- PDF 패널 검색을 PDFKit `findString` 대신 정규화 매칭(`NormalizedText`)으로 바꿨다. 줄바꿈 하이픈·합자(ﬁ, ﬂ)·따옴표 변형·공백 차이를 무시하고 찾으며, PDF 폴백 문단은 가져올 때 기억한 페이지(`sourceId: page:N`)부터 찾는다. reader는 드래그 선택만 클릭에서 제외하고 더블클릭 단어 선택은 클릭으로 처리한다.
- PDF 패널 이동을 고쳤다. 클릭한 문장(번역 문장이면 대응 원문 문장들)을 전부 찾아 노란 하이라이트 주석으로 칠하고 첫 문장을 화면 가운데로 스크롤한다. 문장 전체 → 앞 14/10/7/5/4단어 → 중간 6단어 순으로 검색한다.
- 설정 변경의 적용 시점을 정리했다. 러너가 배치마다 현재 설정의 provider를 새로 받으므로 진행 중인 번역도 다음 배치부터 바뀐 엔진·모델을 쓴다. 툴바에 엔진·모델 메뉴를 넣었고, "현재 설정으로 다시 번역"(⌥⇧⌘T, CLI `--force`)으로 기존 번역을 버리고 전체를 다시 돌릴 수 있다.
- 설정 창의 모델 선택을 목록(picker)으로 바꿨다. Codex는 `~/.codex/models_cache.json`(codex가 실행될 때마다 갱신)을 읽어 모델·지원 reasoning 단계를 보여주고, Claude CLI는 목록 명령이 없어 별칭(fable/opus/sonnet/haiku)+전체 id 내장 목록에 직접 입력을 더했다 (`ModelCatalog`).

### Improvements
- Claude CLI를 `--bare` 없이 `--system-prompt` + `--tools ""`로 호출해 호출당 컨텍스트를 약 38k에서 17k 토큰으로 줄였다.
- LaTeXML이 `</a>illustrates`처럼 참조 뒤 공백을 빼는 경우를 추출 단계에서 보정한다.

### Open Notes
- PDF 폴백은 문단·제목 휴리스틱만 있다. 수식은 텍스트로 남고 그림은 PDF 패널에서만 본다.
- 번역 품질: Claude(sonnet)는 6문단 약 45초, Codex(기본 모델, low)는 4문단 약 18초. 용어 순서 규칙(영어 먼저) 강화 후 prompt version v2-2.
- 앱 화면은 아직 사용자가 직접 확인하지 않았다.

## 2026-04-13

### Implemented Updates
- 첫 페이지 front matter에서 제목만 남기고 저자/소속/이메일/기여 주석을 더 강하게 제외하도록 추출 규칙을 보강하고, 제목은 heading으로 승격해 번역본에서도 더 크게 표시되게 조정했다.
- 페이지별 `PDF | 번역(내부 스크롤)` 카드형 레이아웃을 복구하고, 카드형 레이아웃 안에서 번역 새로고침과 빈 상태 헤더도 함께 보이도록 조정했다.
- `codex-cli` provider를 stdin 기반 `codex exec -` 호출로 바꿔 non-TTY 서버 child process에서 느려지거나 꼬이던 실행 경로를 안정화하고, 기본 provider도 다시 Codex 우선으로 조정했다.
- PDF 렌더를 `devicePixelRatio` 대응 고해상도 canvas로 바꿔 원본 PDF 표시가 흐리게 보이던 문제를 완화했다.
- 추출 단계에 front matter/footnote/email 필터를 추가하고 extractor 버전 변경 시 동일 PDF도 재파싱되도록 조정해 제목·저자·주석 같은 잡텍스트 번역을 줄였다.
- 업로드/URL 입력 PDF를 로컬 저장 후 `/api/documents/:id/pdf`로 서빙하도록 바꿔, 원격 PDF 직접 로드 대신 안정적인 로컬 뷰어 경로를 사용하게 조정했다.
- URL 기반 PDF 가져오기 API에 최소 guardrail을 추가해 `http/https`만 허용하고, 로컬/사설 네트워크 주소 차단, timeout, 파일 크기 제한, content-type 검사를 적용했다.
- 좌측 패널에 원문 텍스트 뷰를 추가하고 `원문 / PDF` 전환 UI를 넣어, 기본적으로 원문과 번역을 나란히 읽을 수 있게 조정했다.
- 원문과 번역 패널을 페이지별 섹션으로 묶고 `Page N` 헤더를 추가해 긴 논문에서도 읽기 흐름을 따라가기 쉽게 정리했다.
- 기본 provider 선택을 `claude-cli` 우선 자동 감지 방식으로 바꿔 non-TTY 서버 프로세스에서 `codex exec` timeout으로 번역이 실패하던 경로를 피하도록 조정했다.
- `codex-cli` provider가 Git 저장소가 아닌 작업 디렉토리에서도 실행되도록 `codex exec --skip-git-repo-check`를 사용하게 수정했다.
- Next/Turbopack 서버 라우트에서 `pdf.js` fake worker import가 깨지지 않도록 서버 파싱 경로를 보강했다.
- `next/font/google` 의존성을 제거하고 시스템 폰트 스택으로 전환해 오프라인/제한된 네트워크 환경에서도 빌드 가능하게 조정했다.
- Codex 번역 호출을 `gpt-5.4-mini` + `low` reasoning으로 낮추고 기본 배치 크기를 20으로 올려 번역 지연을 줄이도록 조정했다.

### Improvements
- 앱 런처 경로(`127.0.0.1:3210`)에서 PDF 업로드 후 서버 파싱과 Codex CLI 번역이 이어지는 실제 런타임 경로를 안정화했다.

### Open Notes
- 현재 `npm run build`는 Google Fonts(`Geist`, `Geist Mono`) fetch 실패 때문에 이 환경에서 계속 깨질 수 있다.
- 더 빠른 체감이 필요하면 배치 크기, 모델, reasoning 강도를 환경변수로 더 조정할 수 있다.

## 2026-04-12

### Implemented Updates
- 앱 런처가 `npm run paperlens`를 쓰도록 실행 진입점을 분리했다.
- GUI 환경에서도 `npm`을 찾도록 런처 스크립트의 PATH 해석을 보강했다.
- `macos/PaperLens.icon`의 Icon Composer 렌더 결과를 canonical 앱 아이콘 소스로 사용하도록 전환했다.
- Composer 프리뷰 export 파일 `macos/PaperLens-composer-1024.png`를 추가했다.
- 다크 배경 아이콘을 포함한 `PaperLens.app`를 새로 재생성했다.
- canonical 앱 아이콘 파일 `macos/PaperLens.icns`를 추가했다.
- 앱 아이콘 배경 대비를 높이기 위한 재생성 스크립트 `scripts/rebuild_app_icon.py`를 추가했다.
- 더블클릭으로 실행할 수 있는 macOS 런처 구조를 추가했다.
  - `scripts/launch_paperlens.sh`
  - `scripts/stop_paperlens.sh`
- Obsidian vault 루트 `AGENTS.md`와 `~/workspace/PaperLens/AGENTS.md`의 역할을 분리해 명시했다.
- `~/workspace/PaperLens/AGENTS.md`를 코드 작업의 canonical project instruction file로 지정했다.
- Obsidian 쪽 `35_Projects/PaperLens/AGENTS.md`는 reference copy임을 명시했다.
- 프로젝트 디렉토리를 iCloud Drive 경로에서 `~/workspace/PaperLens`로 이동했다.
- SQLite 경로를 적응형으로 해석하도록 변경했다.
  - `PAPERLENS_DB_PATH`
  - `PAPERLENS_DATA_DIR/paperlens.db`
  - fallback: `<cwd>/data/paperlens.db`
- DB 디렉토리가 없을 때 자동 생성되도록 조정했다.
- 프로젝트 소개 문서 `PROJECT_OVERVIEW.md`를 추가했다.
- 프로젝트 전용 운영 지침을 담은 루트 `AGENTS.md`를 정리했다.

### Improvements
- 공백과 iCloud 동기화 이슈가 섞인 경로 의존성을 줄였다.
- 이후 경로 이동이나 다른 실행 위치에서도 DB 경로를 환경변수로 고정할 수 있게 했다.
- 앞으로의 작업이 날짜별 기록으로 누적되도록 문서 구조를 정리했다.

### Open Notes
- 현재 전체 `npm run lint`는 `public/pdf.worker.min.mjs`에서 대량 경고/에러가 발생해 신호가 흐리다.
- 필요하면 lint 대상 제외 또는 vendor asset 처리 방식을 별도로 정리해야 한다.

---

## Update Template

```md
## YYYY-MM-DD

### Implemented Updates
- change

### Improvements
- improvement

### Open Notes
- follow-up note
```
