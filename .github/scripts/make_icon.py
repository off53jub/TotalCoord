"""トータルコーデのアイコンを描いて PNG に書き出す（2026-11-28）。

    python .github/scripts/make_icon.py

TotalCoord/Assets.xcassets/AppIcon.appiconset/icon-1024.png を書き直す。Pillow が要る。
青み寄りの紫の地に、白いハンガーと小さな光（髪・メイクまでの全身のコーデ）。透明は使わない（App Store の決まり）。
"""
import math
import os

from PIL import Image, ImageDraw, ImageFilter

S = 1024
K = 4  # なめらかにするため 4 倍で描いて縮める
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
OUT = os.path.join(ROOT, "TotalCoord", "Assets.xcassets", "AppIcon.appiconset", "icon-1024.png")

TOP = (88, 104, 196)     # 青み寄りの紫
BOTTOM = (150, 120, 210)  # 薄い藤色
WHITE = (255, 255, 255)


def main() -> None:
    n = S * K
    grad = Image.new("RGB", (1, n))
    for y in range(n):
        t = y / (n - 1)
        grad.putpixel((0, y), tuple(int(TOP[i] + (BOTTOM[i] - TOP[i]) * t) for i in range(3)))
    img = grad.resize((n, n))

    # ハンガー
    layer = Image.new("RGBA", (n, n), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    w = int(n * 0.045)
    cx = n // 2
    hook_top = int(n * 0.22)
    neck = int(n * 0.40)
    # 上のかぎ
    r = int(n * 0.075)
    d.arc([cx - r, hook_top, cx + r, hook_top + 2 * r], start=165, end=90, fill=WHITE, width=w)
    d.line([(cx, hook_top + 2 * r), (cx, neck - w // 2)], fill=WHITE, width=w)
    d.ellipse([cx - w // 2, hook_top + 2 * r - w // 2, cx + w // 2, hook_top + 2 * r + w // 2], fill=WHITE)
    # 肩の三角
    left = (int(n * 0.16), int(n * 0.66))
    right = (int(n * 0.84), int(n * 0.66))
    d.line([(cx, neck), left], fill=WHITE, width=w, joint="curve")
    d.line([(cx, neck), right], fill=WHITE, width=w, joint="curve")
    d.line([left, right], fill=WHITE, width=w)
    for p in (left, right, (cx, neck)):
        d.ellipse([p[0] - w // 2, p[1] - w // 2, p[0] + w // 2, p[1] + w // 2], fill=WHITE)

    # 小さな光（4 つの角の星）2 つ
    def sparkle(x: int, y: int, size: int) -> None:
        pts = []
        for k in range(8):
            rr = size if k % 2 == 0 else size * 0.28
            a = math.pi / 4 * k - math.pi / 2
            pts.append((x + rr * math.cos(a), y + rr * math.sin(a)))
        d.polygon(pts, fill=WHITE)

    sparkle(int(n * 0.74), int(n * 0.26), int(n * 0.085))
    sparkle(int(n * 0.84), int(n * 0.40), int(n * 0.045))
    sparkle(int(n * 0.50), int(n * 0.80), int(n * 0.05))

    shadow = layer.split()[3].filter(ImageFilter.GaussianBlur(n * 0.012))
    dark = Image.new("RGBA", (n, n), (40, 30, 90, 0))
    dark.putalpha(shadow.point(lambda v: int(v * 0.35)))
    img = img.convert("RGBA")
    img.alpha_composite(dark, (0, int(n * 0.008)))
    img.alpha_composite(layer)
    img = img.convert("RGB").resize((S, S), Image.LANCZOS)
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    img.save(OUT, "PNG")
    print("書き出しました:", OUT)


if __name__ == "__main__":
    main()
