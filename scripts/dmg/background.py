"""Renders the DMG window background (W x 440 pt) at 1x and 2x: glow above the icon, black under its label.
Usage: python3 scripts/dmg/background.py VoiceInk/Assets.xcassets/AppIcon.appiconset/256-mac.png scripts/dmg/background 920"""
import sys
from PIL import Image, ImageDraw, ImageFilter, ImageFont

icon_path, out, W = sys.argv[1], sys.argv[2], int(sys.argv[3])
H, BLUE, SF = 440, (43, 154, 232), '/System/Library/Fonts/SFNS.ttf'
LINES = [  # (y, text, size, weight, color)
    (300, 'Double-click to install', 28, 'Semibold', (255, 255, 255)),
    (334, 'It copies itself to Applications and opens.', 15, 'Regular', (150, 160, 178)),
]

def font(size, weight, s):
    f = ImageFont.truetype(SF, size * s)
    f.set_variation_by_name(weight)
    return f

for s in (1, 2):
    img = Image.new('RGB', (W * s, H * s), (3, 4, 8))
    glow = Image.new('L', img.size, 0)
    ImageDraw.Draw(glow).ellipse([(W / 2 - 260) * s, -60 * s, (W / 2 + 260) * s, 200 * s], fill=140)
    img = Image.composite(Image.new('RGB', img.size, BLUE), img, glow.filter(ImageFilter.GaussianBlur(60 * s)))
    d = ImageDraw.Draw(img)
    title, tf = 'Voice Messages Dictate', font(20, 'Semibold', s)
    icon = Image.open(icon_path).convert('RGBA').resize((26 * s, 26 * s), Image.LANCZOS)
    x0 = (W * s - (34 * s + d.textlength(title, font=tf))) / 2
    img.paste(icon, (int(x0), 31 * s), icon)
    d.text((x0 + 34 * s, 44 * s), title, font=tf, fill='white', anchor='lm')
    for y, text, size, weight, color in LINES:
        d.text((W * s / 2, y * s), text, font=font(size, weight, s), fill=color, anchor='mm')
    img.save(f'{out}{"@2x" if s == 2 else ""}.png')
