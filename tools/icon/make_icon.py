"""Draws the Sinefield app icon: tools/icon/make_icon.py <out.png>

1024x1024, opaque RGB (App Store Connect rejects icons with an alpha
channel). iOS rounds the corners itself, so the square stays square.
Colors match the game: the navy background from draw.odin, the white
sineball, its fading trail in SKY_BLUE, and one red mine.
"""
import math
import random
import sys

from PIL import Image, ImageDraw, ImageFilter

SIZE = 1024
BG = (10, 13, 31)            # 0.04, 0.05, 0.12
SKY = (115, 204, 255)        # SKY_BLUE 0.45, 0.8, 1
WHITE = (255, 255, 255)
RED = (230, 38, 38)          # mine 0.9, 0.15, 0.15


def mix(a, b, t):
    return tuple(round(x + (y - x) * t) for x, y in zip(a, b))


def square(d, cx, cy, half, color):
    d.rectangle([cx - half, cy - half, cx + half, cy + half], fill=color)


def main(out):
    img = Image.new("RGB", (SIZE, SIZE), BG)
    d = ImageDraw.Draw(img)

    # A few dim stars, fixed seed so the icon is reproducible.
    rng = random.Random(7)
    for _ in range(40):
        x, y = rng.randrange(40, SIZE - 40), rng.randrange(40, SIZE - 40)
        s = rng.choice([3, 4, 6])
        square(d, x, y, s // 2, mix(BG, WHITE, rng.uniform(0.08, 0.22)))

    # The wave: head on the right at a crest, trail fading out to the left.
    head_x, mid_y, amp = 690, 560, 190
    wavelen = 620.0

    def wave_y(x):
        return mid_y - amp * math.cos((x - head_x) / wavelen * 2 * math.pi)

    steps = 13
    for i in range(steps):
        t = i / steps                        # 0 = oldest
        x = 110 + (head_x - 110) * t
        half = round(10 + 26 * t)
        square(d, x, wave_y(x), half, mix(BG, SKY, 0.15 + 0.7 * t))

    # Soft glow under the head.
    glow = Image.new("RGB", (SIZE, SIZE), (0, 0, 0))
    gd = ImageDraw.Draw(glow)
    square(gd, head_x, wave_y(head_x), 110, SKY)
    glow = glow.filter(ImageFilter.GaussianBlur(70))
    img = Image.blend(img, Image.composite(glow, img, glow.convert("L")), 0.45)
    d = ImageDraw.Draw(img)

    # The sineball.
    square(d, head_x, wave_y(head_x), 62, WHITE)

    # One mine ahead of it, down where the wave goes next.
    mx, my, r = 860, 790, 46
    d.polygon([(mx, my - r), (mx + r, my), (mx, my + r), (mx - r, my)], fill=RED)
    square(d, mx, my, 12, (255, 220, 210))

    img.save(out, "PNG")


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "icon.png")
