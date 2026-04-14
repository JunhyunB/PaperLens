from __future__ import annotations

from pathlib import Path
from PIL import Image, ImageDraw, ImageFilter


ICONSET_DIR = Path("/tmp/paperlens.iconset")


def make_background(size: int) -> Image.Image:
    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))

    pad = max(1, round(size * 0.07))
    radius = max(2, round(size * 0.22))
    rect = (pad, pad, size - pad, size - pad)

    shadow = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    shadow_draw = ImageDraw.Draw(shadow)
    shadow_draw.rounded_rectangle(
        (rect[0], rect[1] + round(size * 0.02), rect[2], rect[3] + round(size * 0.02)),
        radius=radius,
        fill=(0, 0, 0, 110),
    )
    shadow = shadow.filter(ImageFilter.GaussianBlur(radius=max(4, size // 24)))
    canvas.alpha_composite(shadow)

    bg = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    bg_draw = ImageDraw.Draw(bg)
    bg_draw.rounded_rectangle(rect, radius=radius, fill=(30, 32, 38, 255))

    for y in range(size):
        progress = y / max(size - 1, 1)
        tint = int(50 - 18 * progress)
        line = Image.new("RGBA", (size, 1), (tint, tint + 2, tint + 8, 90))
        bg.alpha_composite(line, (0, y))

    inner = max(3, round(size * 0.012))
    inner_rect = (rect[0] + inner, rect[1] + inner, rect[2] - inner, rect[3] - inner)
    bg_draw.rounded_rectangle(inner_rect, radius=max(0, radius - inner), outline=(255, 255, 255, 28), width=max(1, size // 128))

    canvas.alpha_composite(bg)
    return canvas


def rebuild_size(png_path: Path) -> None:
    base = Image.open(png_path).convert("RGBA")
    size = base.width

    background = make_background(size)

    scale = 0.84
    fg_size = max(1, round(size * scale))
    fg = base.resize((fg_size, fg_size), Image.Resampling.LANCZOS)

    composite = background.copy()
    offset = ((size - fg_size) // 2, (size - fg_size) // 2 - round(size * 0.01))
    composite.alpha_composite(fg, offset)
    composite.save(png_path)


def main() -> None:
    for png_path in sorted(ICONSET_DIR.glob("icon_*x*.png")):
        rebuild_size(png_path)


if __name__ == "__main__":
    main()
