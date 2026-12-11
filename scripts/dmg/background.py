"""Render the Finder canvas from docs/dictate_dmg.html. Run python3 scripts/dmg/background.py."""
import json
import math
import re
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

folder = Path(__file__).parent
mock = (folder.parents[1] / "docs/dictate_dmg.html").read_text()
waves = [json.loads(data) for data in re.findall(r"const (?:bars|other)=(\[.*?\]);", mock)]
width, height = 756, 368
x0, y0 = width / 2, 122
scale = 4
sky = [(0, (209, 235, 255)), (.46, (234, 246, 255)), (.70, (246, 251, 255)), (1, (255, 255, 255))]
tint = [(0, (108, 189, 255, 0)), (.23, (33, 143, 232, 163)), (.66, (79, 191, 255, 204)), (1, (105, 200, 255, 24))]


def gradient(stops, t):
    for (a, start), (b, end) in zip(stops, stops[1:]):
        if t <= b:
            return tuple(round(u + (v-u)*(t-a)/(b-a)) for u, v in zip(start, end))
    return stops[-1][1]


palette = [gradient(sky, i/1000) for i in range(1001)]
canvas = Image.new("RGB", (width, height))
canvas.putdata([palette[min(1000, round(math.hypot((x/width-.5)/.52, (y/height-.35)/.82)*1000))]
                for y in range(height) for x in range(width)])
canvas = canvas.resize((width * scale, height * scale), Image.Resampling.BICUBIC)
draw = ImageDraw.Draw(canvas, "RGBA")
for radius, opacity in [(87, 1), (115, .8), (146, .5)]:
    for angle in range(360):
        fade = (1 - math.sin(math.radians(angle))) / 2
        draw.arc([(x0-radius)*scale, (y0-radius)*scale, (x0+radius)*scale, (y0+radius)*scale],
                 angle, angle+1, fill=(255, 255, 255, round(220 * fade * opacity)), width=6)
for side, wave in enumerate(waves):
    for i, h in enumerate(wave):
        x = 59 + 6.2*i
        color = gradient(tint, (x-57)/243)
        if side:
            x = width - x - 3.3
        draw.rounded_rectangle([x*scale, (y0-h/2)*scale, (x+3.3)*scale, (y0+h/2)*scale], 1.65*scale, color)

for tag, y, size, weight, color in [("h1", 266, 27.5, "Semibold", "#112944"), ("p", 304, 15, "Regular", "#52677b")]:
    text = re.search(f"<{tag}>(.*?)</{tag}>", mock)[1]
    font = ImageFont.truetype("/System/Library/Fonts/SFNS.ttf", int(size*scale))
    font.set_variation_by_name(weight)
    draw.text((x0*scale, y*scale), text, font=font, fill=color, anchor="mm")
for factor, suffix in [(1, ""), (2, "@2x")]:
    canvas.resize((width*factor, height*factor), Image.Resampling.LANCZOS).save(folder / f"background{suffix}.png")
