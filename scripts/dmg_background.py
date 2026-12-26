"""Draws the DMG window background (the app's side-by-side view): macos/dmg/background.png and background@2x.png.

Finder draws the two icons and their names on top, at the positions scripts/make_dmg.sh sets:
PaperLens centered at (169, 290), Applications at (491, 290), window content 660 x 420 points.
The picture is a little taller, for macOS versions with a thinner title bar. Needs Google Chrome.
Finder shows black names over a custom background in light and dark mode, so there is one version.
"""
import os
import subprocess
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, 'macos', 'dmg')
CHROME = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
W, H = 660, 440

# Colors: --pl-line, --pl-muted, --pl-fg-2 and the active memo mark of Reader/reader.css.
HTML = '''<!doctype html><meta charset="utf-8"><style>
@font-face { font-family: SFN; src: url(file:///System/Library/Fonts/SFNS.ttf); font-weight: 100 900 }
* { box-sizing: border-box; margin: 0 }
body { position: relative; width: 660px; height: 440px; overflow: hidden; background: #fff; color: #161616;
       font-family: SFN, "Apple SD Gothic Neo", sans-serif; word-break: keep-all }
body > * { position: absolute }
.h { top: 17px; font-size: 12px; color: #757575 }
.t { top: 58px; width: 262px; font-size: 15px; line-height: 1.72 }
.t span { color: #666 }
.l { left: 38px } .r { left: 360px }
mark { background: #fbe694; color: #161616; box-shadow: 0 0 0 1px #e2ae3f; border-radius: 4px; padding: 1px 2px;
       -webkit-box-decoration-break: clone }
svg { left: 0; top: 0 }
</style>
<div class="h l">번역</div><div class="h r">원문</div>
<svg width="660" height="440" fill="none" stroke="#e5e5e5"><path d="M38 42.5H622M330.5 58V262M330.5 318V396"/></svg>
<div class="t l"><mark>PaperLens를 Applications 폴더로 끌어다 놓으세요.</mark> <span>처음 열 때 막히면 시스템 설정의 개인정보 보호 및 보안에서 ‘그래도 열기’를 누르세요.</span></div>
<div class="t r"><mark>Drag PaperLens to the Applications folder.</mark> <span>If macOS blocks it the first time, click Open Anyway in System Settings, under Privacy &amp; Security.</span></div>
<svg width="660" height="440" fill="none" stroke="#c98f12" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round"><path d="M262 290H398M388 280l10 10-10 10"/></svg>
'''

if __name__ == '__main__':
    os.makedirs(OUT, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        page = os.path.join(tmp, 'background.html')
        with open(page, 'w', encoding='utf-8') as f:
            f.write(HTML)
        for scale, name in ((1, 'background.png'), (2, 'background@2x.png')):
            subprocess.run([CHROME, '--headless=new', '--disable-gpu', '--hide-scrollbars', '--allow-file-access-from-files',
                            f'--user-data-dir={tmp}/profile', f'--force-device-scale-factor={scale}', f'--window-size={W},{H}',
                            f'--screenshot={os.path.join(OUT, name)}', 'file://' + page], check=True, capture_output=True)
    print('wrote', OUT)
