"""Draws the DMG window background (paper style): macos/dmg/background.png and background@2x.png.

Finder draws the two icons and their names on top, at the positions scripts/make_dmg.sh sets:
PaperLens centered at (170, 160), Applications at (490, 160), window content 660 x 420 points.
Run with the system or conda Python that has Pillow: python3 scripts/dmg_background.py
"""
import os
from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, 'macos', 'dmg')
GOTHIC = '/System/Library/Fonts/AppleSDGothicNeo.ttc'
SERIF = '/System/Library/Fonts/NewYork.ttf'
W, H = 660, 420
AX, BX, IY = 170, 490, 160
HINT = '처음 열 때 막히면  시스템 설정 › 개인정보 보호 및 보안 › 그래도 열기'


def draw(k):
    img = Image.new('RGB', (W * k, H * k), (247, 242, 230))
    d = ImageDraw.Draw(img)
    gothic = lambda size: ImageFont.truetype(GOTHIC, size * k)
    serif = ImageFont.truetype(SERIF, 24 * k)
    for y in range(56 * k, H * k, 24 * k):                                   # notebook lines
        d.line((0, y, W * k, y), fill=(232, 224, 205), width=1)
    d.line((48 * k, 0, 48 * k, H * k), fill=(226, 180, 170), width=k)       # margin line
    d.text((64 * k, 18 * k), 'PaperLens', font=serif, fill=(60, 48, 36))
    x = 64 * k + d.textlength('PaperLens', font=serif) + 12 * k
    d.text((x, 27 * k), '논문을 한국어로 읽기', font=gothic(13), fill=(140, 120, 96))
    color = (150, 110, 70)                                                   # arrow between the icons
    x0, x1, head = (AX + 92) * k, (BX - 92) * k, 11 * k
    d.line((x0, IY * k, x1 - head * 0.6, IY * k), fill=color, width=2 * k)
    d.polygon([(x1, IY * k), (x1 - head, IY * k - head * 0.65), (x1 - head, IY * k + head * 0.65)], fill=color)
    label = '번역본은 여기로'
    d.text(((AX + BX) / 2 * k - d.textlength(label, font=gothic(11)) / 2, (IY - 26) * k), label, font=gothic(11), fill=color)
    hint = gothic(12)
    d.text(((W * k - d.textlength(HINT, font=hint)) / 2, 352 * k), HINT, font=hint, fill=(130, 110, 90))
    return img


if __name__ == '__main__':
    os.makedirs(OUT, exist_ok=True)
    draw(1).save(os.path.join(OUT, 'background.png'))
    draw(2).save(os.path.join(OUT, 'background@2x.png'))
    print('wrote', OUT)
