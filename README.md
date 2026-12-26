# PaperLens

Download: **[PaperLens.dmg](https://github.com/ddoch11/PaperLens/releases/latest/download/PaperLens.dmg)** (macOS 15 이상, Apple Silicon)

논문과 웹 글을 한국어로 번역해 읽는 macOS 앱. 번역문을 글처럼 읽다가 문장에 마우스를 올리면 원문의 대응 문장이 같이 밝아진다.

- **arXiv 논문**: arXiv HTML에서 섹션·수식·그림·표를 그대로 가져와 번역 / 대조 화면으로 읽는다.
- **PDF 파일**: 원본 PDF의 글 자리에 한국어를 채운 번역 PDF를 만들고, 원본과 나란히 놓고 문장을 서로 연결한다.
- **웹 페이지**: 원본 페이지를 그대로 띄우고 글자만 한국어로 바꾼다. 원문 페이지와 나란히 놓고 같이 스크롤할 수 있다.
- **번역 엔진**: 내 Mac에 설치된 `claude` CLI 또는 `codex` CLI. API 키가 아니라 각자의 구독 로그인을 쓴다.

## 설치

### 필요한 것

- macOS 15 이상, Apple Silicon Mac
- 번역 엔진 둘 중 하나 (없으면 가져오기는 되지만 번역이 안 된다): Claude Code(`claude`) 또는 Codex CLI(`codex`). 질문에는 Antigravity CLI(`agy`, Gemini)도 쓸 수 있다.
- 로그인은 앱 안에서 한다: 처음 설정 창, 설정(⌘,) > "계정", 또는 위 막대의 엔진 메뉴 > "계정 로그인...". 단추를 누르면 브라우저에 로그인 페이지가 열리고, 비밀번호는 앱에 저장되지 않는다.

### 방법 1: DMG로 설치

1. [PaperLens.dmg](https://github.com/ddoch11/PaperLens/releases/latest/download/PaperLens.dmg) 를 받는다. (비공개 저장소라 GitHub에 로그인돼 있어야 받아진다.)
2. DMG를 열고 PaperLens를 Applications 폴더로 끌어 넣는다.
3. 처음 열 때 macOS가 "확인되지 않은 개발자"라며 막는다 (Apple 서명이 없는 앱이라 그렇다). 한 번만 아래 둘 중 하나를 한다.
   - 시스템 설정 > 개인정보 보호 및 보안 > 맨 아래 "PaperLens ... 그래도 열기"
   - 또는 터미널에서 `xattr -dr com.apple.quarantine /Applications/PaperLens.app`

### 방법 2: 소스에서 빌드

Xcode 또는 Command Line Tools(`xcode-select --install`)가 필요하다.

```bash
git clone https://github.com/ddoch11/PaperLens.git
cd PaperLens
scripts/build_app.sh --install      # /Applications/PaperLens.app 설치
```

직접 빌드한 앱은 macOS가 막지 않는다. `scripts/make_dmg.sh` 는 배포용 DMG를 `build/` 에 만든다.

### 업데이트

앱을 열 때 새 버전이 있으면 알림이 뜨고, "지금 업데이트"를 누르면 앱이 새 버전을 받아 스스로 바뀐 뒤 다시 열린다(2.0.x를 쓰고 있다면 0.0.5는 DMG를 한 번 직접 받아야 한다. 2026년 12월 26일에 번호를 0.0.5부터 새로 매겨서, 2.0.x 앱은 새 버전이 나와도 알아채지 못한다). 라이브러리와 번역은 그대로 남는다. 메뉴 PaperLens > "업데이트 확인..."으로 직접 확인할 수도 있다. 지금 설치된 버전은 그 메뉴 항목 옆과 설정(⌘,) 맨 아래 "버전"에 나온다.

저장소가 비공개라 업데이트 확인에는 GitHub CLI 로그인이 필요하다. `brew install gh` 후 `gh auth login` 을 한 번 해 두면 된다. 없으면 알림이 뜨지 않을 뿐 앱은 그대로 쓸 수 있다.

새 버전을 내는 쪽은 `scripts/release.sh <버전> "<바뀐 점>"` 한 줄이다.

### 처음 실행

처음 열면 "PaperLens 시작하기" 창이 뜬다.

1. 번역 엔진(Claude / Codex)을 고른다. 설치·로그인 여부가 바로 표시된다.
2. 번역본을 둘 곳을 고른다. "Obsidian vault에 노트로 정리"는 vault 폴더(Obsidian이 아는 vault는 목록에 나온다)와 새 논문 노트 폴더, 번역본 폴더, 읽은 논문 노트 폴더, 노트 템플릿을 정한다. "Obsidian 안 씀"이면 앱 안에서만 읽는다.
3. 이 창은 PaperLens 메뉴 > "처음 설정 다시 열기..."로 다시 열 수 있고, 같은 항목은 설정(⌘,)에도 있다.
4. ⌘N으로 arXiv 링크·id, 웹 페이지 링크, PDF 링크나 파일을 넣는다.

## 사용

1. ⌘N → arXiv 링크나 id, 웹 링크 입력 (PDF 파일을 사이드바에 떨어뜨려도 됨). 가져오기가 끝나면 번역이 자동으로 시작되고, 번역된 문단부터 읽을 수 있다.
2. 보기 전환(위쪽 가운데)으로 번역 / 대조를 바꾼다. 대조는 번역이 왼쪽, 원문이 오른쪽이다. ⇧⌘O 로도 전환한다.
3. arXiv 논문은 ⇧⌘P 로 원본 PDF 패널을 열고, 문단을 클릭하면 PDF의 해당 위치로 이동한다.
4. PDF 파일(⌘N → "PDF 파일 선택..." 또는 드롭)은 레이아웃 유지 모드로 들어오고, 번역이 끝나면 `translated.pdf`가 만들어져 "PDF 대조"(⇧⌘L) 화면이 열린다. 번역 중에도 25초마다 번역 PDF를 갱신한다. 논문 메뉴 "번역 PDF 다시 만들기"로 수동 갱신.
5. 설정(⌘,)에서 엔진·모델·논문 하나당 동시 호출 수·호출 제한 시간·vault 경로를 바꾼다. 모델 목록은 설치된 CLI(`claude`, `codex`, `agy`)에 직접 물어본 것이라 CLI를 업데이트하면 따라 바뀐다. "항상 최신"의 `opus` 같은 이름을 고르면 새 버전이 나와도 다시 고를 필요가 없다.

6. 논문은 한꺼번에 여러 편 넣어도 된다. 먼저 시작한 논문부터 차례로, 모두 합쳐 9개까지 호출한다. 사용 한도를 다 쓰면 풀리는 시각까지, 서버가 붐비면 잠시 기다렸다가 스스로 이어서 한다(앱을 켜 두어야 한다). 위 막대에 언제 이어지는지 나오고 "지금 시도"로 바로 불러 볼 수 있다.
7. 번역하지 못한 문단에는 이유가 함께 나온다. 위 막대의 "실패 이유"에서 모아 보고 다시 번역할 수 있다. 지난 실패와 기다림은 라이브러리 폴더의 `failures.log`에 남는다.

라이브러리와 번역은 `~/Library/Application Support/PaperLens/` 에 저장된다.

### Obsidian vault 연동 (선택)

설정에 vault 경로를 넣으면 번역이 끝날 때 자동으로 내보낸다. vault에는 `11_Translations/<논문 제목>/` (translation.json, 번역.md, figures/, paper.pdf, 레이아웃 모드면 translated.pdf와 색인)과 `10_INBOX/<논문 제목>.md` (`번역:`·`PDF:` 링크 포함)가 생긴다. 같은 arXiv id의 노트가 이미 있으면 본문은 건드리지 않고 frontmatter에 링크만 더한다. 폴더 이름(위 이름은 기본값)과 노트 템플릿은 처음 설정이나 설정(⌘,)에서 바꾼다. 없는 폴더는 처음 내보낼 때 만든다.

### 웹 페이지

arXiv가 아닌 웹 링크를 넣으면 원본 페이지를 그대로 띄우고 글자만 한국어로 바꾼다. 배치, 링크, 사이트의 hover 같은 동작은 그대로 남는다. 번역 문장에 마우스를 올리면 원문이 뜨고, 보기 전환의 "원문"을 누르면 번역을 걷어 낸 원래 페이지가 된다. `.pdf`로 끝나는 링크는 내려받아 PDF로 가져온다. 그림·캔버스 안의 글자, 코드, 참고문헌은 번역하지 않는다. 보기 전환의 "대조"는 번역 페이지와 원문 페이지를 나란히 놓고 스크롤과 문장 강조를 서로 맞춘다. 사이트 글이 바뀌면 논문 메뉴의 "웹 페이지 다시 읽기"(⇧⌘R)로 바뀐 문단만 다시 번역한다. 페이지를 매번 사이트에서 불러오므로 인터넷 연결이 필요하고, vault 내보내기는 아직 없다.

### 여기까지 읽음 (책갈피)

문단과 문단 사이에 마우스를 올리면 점선이 보인다. 누르면 "여기까지 읽음" 선이 그어지고, 읽은 글은 조금 흐려진다. 논문마다 하나이고, 다른 곳을 누르면 그리로 옮겨 온다. 선을 누르면 지워진다.

- ⌘D: 지금 보는 곳에 긋거나 지운다. PDF에서는 마우스가 놓인 문단에 긋는다.
- ⇧⌘D: 선이 있는 곳으로 간다. 논문을 다시 열면 그 자리에서 시작한다.
- 왼쪽 목록에는 어디까지 읽었는지가 "49% · 절 이름"과 막대로 나온다.
- PDF는 문단 사이가 좁아 글자가 옆 여백에 나온다.

### 그림 크게 보기

논문의 그림을 누르면 창이 어두워지면서 그림이 크게 뜬다. 아래에 번역된 설명이 나오고 "원문 보기"로 영어 설명도 본다.

- 확대·축소: 트랙패드에서 두 손가락 벌리기, 두 번 누르기, ⌘+ / ⌘-. ⌘0은 화면에 맞춤. 확대한 그림은 끌어서 옮긴다.
- 앞뒤 그림: 왼쪽·오른쪽 화살표 키, 또는 두 손가락으로 옆으로 쓸기.
- 복사 ⌘C, 파일로 저장 ⌘S (선으로 그린 그림은 PNG나 PDF로, arXiv 논문은 SVG로도 저장한다). 오른쪽 클릭 메뉴에서 설명만 복사할 수도 있다.
- "따로 띄우기": 그림만 작은 창으로 띄워 글과 나란히 본다. 여러 개 띄울 수 있다.
- 닫기: esc, ⌘W, 또는 그림 바깥을 누른다.

arXiv 논문, PDF, 웹 페이지에서 모두 된다.

- PDF: 번역본과 원본 어느 쪽의 그림을 눌러도 된다. "Figure N" 설명이 붙은 그림만 찾는다.
- 웹 페이지: 누르면 사이트가 스스로 반응하는 그림(누르면 바뀌는 도표 등)은 원래 동작을 그대로 둔다. 그런 그림은 오른쪽 클릭하고 "그림 크게 보기"를 고른다.

### 찾기

모든 논문에서 찾기: 왼쪽 목록 맨 위의 검색 칸(⇧⌘F). 먼저 어디서 찾을지 고른다.

- "내용"(기본): 번역문과 원문, 내가 쓴 메모, 질문과 답. 나온 곳이 많은 논문부터 보이고, 메모나 질문에 있는 논문이 맨 앞이다. "본문 12곳"을 누르면 나온 문장이 모두 펼쳐진다.
- "제목": 영어와 한국어 제목, 저자, arXiv 번호.

결과를 누르면 그 논문의 그 문장으로 가서 표시한다. 위아래 화살표와 Return으로도 고르고, esc로 지운다. 한글은 쓰는 도중에도 찾는다("언런"까지만 써도 "언러닝"이 나온다). 낱말 여러 개는 한 문단에 모두 있으면 순서와 상관없이 찾는다. arXiv 논문의 표 안과 참고문헌, 코드는 찾지 않는다.

지금 보는 논문에서 찾기: ⌘F로 찾기 막대를 열고 Return 또는 ⌘G로 다음, ⇧⌘G로 이전 결과로 간다. 읽기 화면, 웹 페이지, PDF 대조에서 동작하고, 대조 화면에서는 양쪽을 함께 찾는다.

## CLI

```bash
swift run paperlens-cli import 2404.16130 -o out/2404.16130     # arXiv HTML -> translation.json (+figures)
swift run paperlens-cli import paper.pdf -o out/paper           # PDF: arXiv 스탬프 있으면 HTML 경로, 없으면 구조 폴백
swift run paperlens-cli layout-import paper.pdf -o out/paper    # PDF 레이아웃 유지 모드: layout.json + translation.json
swift run paperlens-cli layout-debug out/paper --page 0 -o p0.png   # 블록 추출 결과 확인 (역할별 색 상자)
swift run paperlens-cli render-pdf out/paper                    # 번역된 문단으로 translated.pdf + layout-index.json 생성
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
