#!/usr/bin/env python3
"""SaveIt app icon (original): blue-violet gradient, white photo card with a bold download arrow."""
import os
from PIL import Image, ImageDraw, ImageFilter

S = 2048
OUT = os.path.join(os.path.dirname(__file__), "..", "SaveIt", "Assets.xcassets", "AppIcon.appiconset", "AppIcon-1024.png")

top, bot = (46, 123, 255), (107, 77, 255)
big = Image.linear_gradient("L").resize((S * 2, S * 2)).rotate(45, resample=Image.BICUBIC)
grad = big.crop((S // 2, S // 2, S // 2 + S, S // 2 + S))
img = Image.composite(Image.new("RGB", (S, S), bot), Image.new("RGB", (S, S), top), grad).convert("RGBA")

glow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ImageDraw.Draw(glow).ellipse([S * .05, S * .0, S * .85, S * .6], fill=(150, 200, 255, 110))
img = Image.alpha_composite(img, glow.filter(ImageFilter.GaussianBlur(200)))

# shadowed white card
shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
card = [S * .22, S * .2, S * .78, S * .8]
ImageDraw.Draw(shadow).rounded_rectangle([card[0], card[1] + S * .03, card[2], card[3] + S * .03], int(S * .09), fill=(20, 10, 80, 110))
img = Image.alpha_composite(img, shadow.filter(ImageFilter.GaussianBlur(60)))
d = ImageDraw.Draw(img)
d.rounded_rectangle(card, int(S * .09), fill=(255, 255, 255, 255))

# little mountain + sun (photo hint) at the bottom of the card
blue = (46, 123, 255, 255)
light = (205, 222, 255, 255)
d.polygon([(S * .28, S * .74), (S * .42, S * .58), (S * .52, S * .68), (S * .6, S * .61), (S * .72, S * .74)], fill=light)

# bold download arrow
cx = S * .5
w = S * .075
d.rounded_rectangle([cx - w / 2, S * .29, cx + w / 2, S * .52], int(w / 2), fill=blue)
d.polygon([(cx - S * .14, S * .45), (cx + S * .14, S * .45), (cx, S * .6)], fill=blue)
d.rounded_rectangle([S * .33, S * .64, S * .67, S * .69], int(S * .025), fill=blue)

img = img.convert("RGB").resize((1024, 1024), Image.LANCZOS)
os.makedirs(os.path.dirname(OUT), exist_ok=True)
img.save(OUT, "PNG")
print("wrote", OUT)
