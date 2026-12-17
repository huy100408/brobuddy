#!/usr/bin/env python3
"""BroBuddy macOS app icon and in-app art, rendered from the real 3D model (BroBuddy.glb).

    python3 scripts/generate_brobuddy_icons.py [--keep DIR]

Needs Node + Playwright + Google Chrome (scripts/icon3d/render.mjs, WebGL on the real GPU),
three from website/node_modules, Pillow + numpy, and iconutil. BROBUDDY_GLB overrides the model
path (default ../BroBuddy-Kit/BroBuddy.glb next to the repo); PLAYWRIGHT_DIR points at a
Playwright install if `require('playwright')` cannot find one.

Writes
  Assets/Icons/BroBuddy.iconset + BroBuddy.icns, BroBuddy-1024.png, BroBuddy-256.png  (Dock/Finder/DMG/Windows)
  BroBuddyApp/Resources/Buddy3D/  macOS-only art: buddy-<pose>.png (256 px head avatars),
      buddy-<pose>-hero.png (640 px full body), buddy-logo.png (icon body), menubar-glyph(@2x).png (template)
The iPhone AppIcon (Assets/Icons/App.xcassets) and Resources/brobuddy_logo.png are deliberately untouched:
the iPhone build is under App Store review.
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile

import numpy as np
from PIL import Image, ImageChops, ImageDraw, ImageFilter

HERE = os.path.dirname(os.path.abspath(__file__))
IOS = os.path.dirname(HERE)
ICONS = os.path.join(IOS, "Assets", "Icons")
ART = os.path.join(IOS, "BroBuddyApp", "Resources", "Buddy3D")
SS = 4  # supersampling: every still renders at 4x and is downscaled with premultiplied Lanczos
HEAD = ["Dome", "Headphones"]

# Head avatars: one crop and scale for every pose (head + headphones only, so the Settings picker and
# chat avatars line up): pose -> (clip, time, face morphs, props hidden)
PORTRAITS = {
    "normal": ("01_idle_normal", 0.0, {}, []),
    "listening": ("02_listening", 2.4, {"Curious": 0.8}, []),
    "typing": ("04_typing_laptop", 0.0, {"Focus": 1.0}, ["Notebook", "OakDesk", "Footstool"]),
    "working": ("05_working_hard", 2.4, {}, ["CodeStudio", "OakDesk", "Footstool"]),
    "success": ("08_celebrating", 0.0, {"Laugh": 1.0}, ["Eureka"]),
    "sleeping": ("02_listening", 2.4, {"Asleep": 1.0}, []),
    "coffee": ("06_drinking_coffee", 1.2, {}, ["Footstool", "Latte", "Aroma"]),
    "tired": ("01_idle_normal", 0.0, {"Fatigue": 1.0}, []),
    "sad": ("10_sad", 3.0, {}, ["Footstool", "Kleenex"]),
    "angry": ("09_angry", 0.0, {}, []),
}
# Full-body heroes: one family for Home, the chat rail and startup. Same fixed camera (he never jumps in
# scale), no desk or monitors (they turned the small rail into a sticker); busy states use standing poses.
HEROES = {
    "normal": ("01_idle_normal", 2.0, {}), "listening": ("02_listening", 2.4, {}),
    "typing": ("03_thinking", 0.0, {}), "working": ("03_thinking", 2.5, {"Focus": 1.0}),
    "success": ("08_celebrating", 0.0, {}), "sleeping": ("02_listening", 2.4, {"Asleep": 1.0}),
    "coffee": ("06_drinking_coffee", 1.2, {}), "tired": ("01_idle_normal", 0.0, {"Fatigue": 1.0}),
    "sad": ("10_sad", 3.0, {}), "angry": ("09_angry", 0.0, {}),
}

# App icon: macOS grid, 1024 canvas with an 824 squircle body; brand blue (#1F85FF) sky.
CANVAS, BODY = 1024, 824
BG_TOP, BG_BOTTOM, GLOW, SHADOW_TINT = (0x63, 0xB0, 0xFF), (0x1F, 0x78, 0xF0), (200, 230, 255), (8, 40, 110)


def render(jobs, tmp):
    path = os.path.join(tmp, "jobs.json")
    with open(path, "w") as f:
        json.dump(jobs, f)
    subprocess.run(["node", os.path.join(HERE, "icon3d", "render.mjs"), path], check=True)


def down(im, px):
    return im.convert("RGBa").resize((px, px), Image.LANCZOS).convert("RGBA")


def squircle(size, n=5.0):
    s = size * SS
    u = (np.arange(s) + 0.5) / s * 2 - 1
    m = (np.abs(u)[None, :] ** n + np.abs(u)[:, None] ** n) <= 1
    return Image.fromarray(m.astype(np.uint8) * 255, "L").resize((size, size), Image.LANCZOS)


def radial(cx, cy, rx, ry, rgb, alpha, power=1.6):
    y, x = np.mgrid[0:BODY, 0:BODY]
    a = np.clip(1 - np.hypot((x - cx) / rx, (y - cy) / ry), 0, 1) ** power * alpha * 255
    layer = np.zeros((BODY, BODY, 4), np.uint8)
    layer[..., :3], layer[..., 3] = rgb, a.astype(np.uint8)
    return Image.fromarray(layer, "RGBA")


def backdrop():
    """Brand-blue sky with depth: lit from behind his head, a touch deeper toward the corners."""
    t = np.linspace(0, 1, BODY)[:, None, None]
    grad = np.array(BG_TOP, float) + (np.array(BG_BOTTOM, float) - np.array(BG_TOP, float)) * t
    body = Image.fromarray((grad * np.ones((BODY, BODY, 3))).astype(np.uint8), "RGB").convert("RGBA")
    # deeper blue toward the lower corners: an inverted soft disc
    y, x = np.mgrid[0:BODY, 0:BODY]
    edge = (np.clip(np.hypot((x - BODY * 0.5) / (BODY * 0.75), (y - BODY * 0.35) / (BODY * 0.8)) - 0.40, 0, 1) * 0.8 * 255)
    deep = np.zeros((BODY, BODY, 4), np.uint8)
    deep[..., :3], deep[..., 3] = (10, 70, 200), edge.astype(np.uint8)
    body.alpha_composite(Image.fromarray(deep, "RGBA"))
    body.alpha_composite(radial(BODY * 0.5, BODY * 0.46, BODY * 0.52, BODY * 0.52, GLOW, 0.85))
    body.alpha_composite(radial(BODY * 0.5, BODY * 0.44, BODY * 0.34, BODY * 0.34, (255, 255, 255), 0.45))
    return body


def icon_body(character, anchor_bottom=True, zoom=1.19, dy=0.21, dx=-0.02):
    """The squircle itself: lit sky, character with a soft cast shadow and a floor glow, sheen, rim.
    Default crop puts both mittens fully below the bottom edge, clear of the corner curves."""
    body = backdrop()
    px = int(BODY * zoom)
    ch = down(character, px)
    cx = (BODY - px) // 2 + int(dx * BODY)
    cy = int(BODY - px + dy * BODY) if anchor_bottom else (BODY - px) // 2
    a = Image.new("L", (BODY, BODY), 0)
    a.paste(ch.getchannel("A"), (cx, cy + int(BODY * 0.025)))
    shadow = Image.new("RGBA", (BODY, BODY), SHADOW_TINT + (0,))
    shadow.putalpha(a.filter(ImageFilter.GaussianBlur(BODY * 0.03)).point(lambda v: int(v * 0.30)))
    body.alpha_composite(shadow)
    if anchor_bottom:  # soft light pooling where his shoulders meet the bottom edge
        body.alpha_composite(radial(BODY * 0.5, BODY * 1.0, BODY * 0.7, BODY * 0.26, (225, 240, 255), 0.7))
    body.alpha_composite(ch, (cx, cy))
    sheen = (np.clip(1 - np.linspace(0, 1, BODY) / 0.45, 0, 1) ** 2 * 0.10 * 255).astype(np.uint8)
    top = Image.new("RGBA", (BODY, BODY), (255, 255, 255, 0))
    top.putalpha(Image.fromarray(np.repeat(sheen[:, None], BODY, 1), "L"))
    body.alpha_composite(top)
    mask = squircle(BODY)
    body.putalpha(ImageChops.multiply(body.getchannel("A"), mask))
    rim = Image.new("RGBA", (BODY, BODY), (255, 255, 255, 0))
    edge = ImageChops.subtract(mask, mask.filter(ImageFilter.MinFilter(7)))
    fade = Image.fromarray((np.clip(1.2 - np.linspace(0, 1, BODY) * 1.6, 0, 1)[:, None] * np.ones((1, BODY)) * 255).astype(np.uint8))
    rim.putalpha(ImageChops.multiply(edge, fade).point(lambda v: int(v * 0.6)))  # glassy top edge
    body.alpha_composite(rim)
    low = Image.new("RGBA", (BODY, BODY), (6, 40, 120, 0))
    low.putalpha(ImageChops.multiply(edge, fade.transpose(Image.FLIP_TOP_BOTTOM)).point(lambda v: int(v * 0.35)))
    body.alpha_composite(low)  # and a slightly deeper bottom edge
    return body


def contact_shadow(still):
    """Soft floor shadow centred under the feet, nudged right/back like the upper-left key light casts it.
    Drawn in 2D (a shadow map gave a hard, lopsided ellipse): broad penumbra + tight contact core."""
    a = np.asarray(still.getchannel("A")) > 128
    rows = np.nonzero(a.any(1))[0]
    bottom = rows[-1]
    feet = a[bottom - int(still.height * 0.03):bottom + 1]
    xs = np.nonzero(feet.any(0))[0]
    cx, w = (xs[0] + xs[-1]) / 2 + still.width * 0.012, (xs[-1] - xs[0])
    out = Image.new("RGBA", still.size, (27, 42, 74, 0))
    shade = Image.new("L", still.size, 0)
    dr = ImageDraw.Draw(shade)
    for width, height, alpha, blur in ((w * 1.7, w * 0.30, 70, 0.022), (w * 1.05, w * 0.12, 95, 0.008)):
        layer = Image.new("L", still.size, 0)
        ImageDraw.Draw(layer).ellipse((cx - width / 2, bottom - height * 0.55, cx + width / 2, bottom + height * 0.45), fill=alpha)
        shade = ImageChops.add(shade, layer.filter(ImageFilter.GaussianBlur(still.width * blur)))
    out.putalpha(shade)
    out.alpha_composite(still)
    return out


def icon(body, size):
    """Body on the 1024 canvas with the standard soft drop shadow, downscaled to `size`."""
    out = Image.new("RGBA", (CANVAS, CANVAS), (0, 0, 0, 0))
    off = (CANVAS - BODY) // 2
    a = Image.new("L", (CANVAS, CANVAS), 0)
    a.paste(body.getchannel("A"), (off, off + 12))
    shadow = Image.new("RGBA", (CANVAS, CANVAS), (0, 0, 0, 0))
    shadow.putalpha(a.filter(ImageFilter.GaussianBlur(16)).point(lambda v: int(v * 0.42)))
    out.alpha_composite(shadow)
    out.alpha_composite(body, (off, off))
    return out if size == CANVAS else down(out, size)


PIXEL16 = [
    "................",
    "................",
    ".....NNNNNN.....",
    "....N......N....",
    "...N..KKWW..N...",
    "...N.KKKWWW.N...",
    "..HNKKKKWWWWNH..",
    "..NNKKKKWWWWNN..",
    "..NNKEKKWWEWNN..",
    "..NNKKKKWWWWNN..",
    "....KKKKWWWW....",
    ".....KKKWWW.....",
    "......KKWW......",
    "................",
    "................",
    "................",
]


def small_icon(px):
    """Hand-drawn 16/32 px icon: the bust is mush that small. Big head on the same blue squircle, straight
    beige/white split, thick headphone band and cups, solid pixel-snapped dot eyes, no cheeks."""
    k = 16
    n = px * k
    g = n / 32  # 32-unit design grid
    im = Image.new("RGBA", (n, n), (0, 0, 0, 0))
    off, side = n * 100 / 1024, n * 824 / 1024
    t = np.linspace(0, 1, n)[:, None, None]
    grad = np.array(BG_TOP, float) + (np.array(BG_BOTTOM, float) - np.array(BG_TOP, float)) * t
    sky = Image.fromarray((grad * np.ones((n, n, 3))).astype(np.uint8), "RGB").convert("RGBA")
    m = Image.new("L", (n, n), 0)
    sq = squircle(int(side)).resize((int(side), int(side)))
    m.paste(sq, (int(off), int(off)))
    sky.putalpha(m)
    im.alpha_composite(sky)
    cx, cy, r = 16 * g, 17.6 * g, 8.6 * g
    navy, beige, white = (27, 42, 74), (236, 214, 178, 255), (250, 248, 244, 255)
    d = ImageDraw.Draw(im)
    d.ellipse((cx - r, cy - r, cx + r, cy + r), fill=white)
    d.pieslice((cx - r, cy - r, cx + r, cy + r), 90, 270, fill=beige)
    out = down(im, px)
    if px == 16:
        # 16 px is pixel art: band clear of the head (so it reads as headphones, not a hood), 2-px cups,
        # straight split at the centre line, eyes mirrored on columns 5 and 10.
        sky_only = down(sky, px)
        colors = {"N": navy + (255,), "H": (74, 96, 150, 255), "K": beige, "W": white, "E": (20, 26, 40, 255)}
        for y, row in enumerate(PIXEL16):
            for x, c in enumerate(row):
                if c in colors:
                    sky_only.putpixel((x, y), colors[c])
        return sky_only
    # Headphones as a separate mask, snapped to solid pixels: no grey fringe on the band at 16 px.
    phones = Image.new("L", (n, n), 0)
    pd = ImageDraw.Draw(phones)
    band_r = 10.6 * g
    pd.arc((cx - band_r, cy - band_r, cx + band_r, cy + band_r), 190, 350, fill=255, width=int(2.4 * g))
    for x0 in (cx - 11.8 * g, cx + 7.8 * g):
        pd.rounded_rectangle((x0, cy - 3.6 * g, x0 + 4.0 * g, cy + 4.6 * g), radius=1.6 * g, fill=255)
    cover = phones.resize((px, px), Image.BOX)
    solid = Image.new("RGBA", (px, px), navy + (255,))
    solid.putalpha(cover.point(lambda v: 255 if v > 100 else 0) if px <= 16 else cover)
    out.alpha_composite(solid)
    # Eyes: whole dark pixels mirrored about the centre (cols 5/10 at 16 px, 2x2 at 32 px).
    e, row = px // 16, round(cy / k) - px // 32
    for x0 in (5 * e, px - 6 * e):
        for dx in range(e):
            for dy_ in range(e):
                out.putpixel((x0 + dx, row + dy_), (20, 26, 40, 255))
    return out


def menubar_glyph(px):
    """Template glyph for the menu bar (18 pt): BroBuddy's head, headband and ear cups (proportions from the
    model: cups ~1.3x the head width), separated by clear gaps, with eye cutouts. Drawn, not rendered, so it
    stays crisp at 18/36 px."""
    k = SS * 2
    n = px * k
    u = n / 36  # design grid is 36 x 36
    def disc(cx, cy, r):
        m = Image.new("L", (n, n), 0)
        ImageDraw.Draw(m).ellipse(((cx - r) * u, (cy - r) * u, (cx + r) * u, (cy + r) * u), fill=255)
        return m
    def rect(x0, y0, x1, y1, r):
        m = Image.new("L", (n, n), 0)
        ImageDraw.Draw(m).rounded_rectangle((x0 * u, y0 * u, x1 * u, y1 * u), radius=r * u, fill=255)
        return m
    head = disc(18, 20.5, 11)
    cups = ImageChops.lighter(rect(2.5, 15, 9.5, 29, 3.2), rect(26.5, 15, 33.5, 29, 3.2))
    band = ImageChops.subtract(disc(18, 20.5, 16), disc(18, 20.5, 13.2))
    band = ImageChops.multiply(band, rect(0, 0, 36, 17, 0))  # top half only, ends tuck into the cups
    gap = cups.filter(ImageFilter.MaxFilter(int(2.2 * u) | 1))
    glyph = ImageChops.lighter(ImageChops.subtract(ImageChops.lighter(head, band), gap), cups)
    eye = 1.9 if px >= 36 else 2.3  # @1x eyes a touch bigger so they stay open
    glyph = ImageChops.subtract(glyph, ImageChops.lighter(disc(13.5, 21.5, eye), disc(22.5, 21.5, eye)))
    im = Image.new("RGBA", (n, n), (0, 0, 0, 0))
    im.putalpha(glyph)
    return down(im, px)


def main():
    keep = sys.argv[sys.argv.index("--keep") + 1] if "--keep" in sys.argv else None
    tmp = keep or tempfile.mkdtemp()
    os.makedirs(tmp, exist_ok=True)
    raw = lambda name: os.path.join(tmp, name + ".png")
    jobs = []
    for pose, (clip, t, morphs, hide) in PORTRAITS.items():
        jobs.append(dict(out=raw("p_" + pose), clip=clip, t=t, morphs=morphs, hide=hide, w=256 * SS, h=256 * SS,
                         rotY=-0.22, fit=dict(names=HEAD, pad=-0.02, shiftY=-0.05, elev=0.1)))
    for pose, (clip, t, morphs) in HEROES.items():
        jobs.append(dict(out=raw("h_" + pose), clip=clip, t=t, morphs=morphs, w=640 * SS, h=640 * SS, fov=14, rotY=-0.18,
                         pos=[0, 1.5 + 0.16 * 17, 17], target=[0, 1.5, 0]))
    # Icon: head tilt from the listening loop, eyes open, a slight 3/4 turn, stronger rims for the blue.
    jobs.append(dict(out=raw("icon_bust"), clip="02_listening", t=2.4, w=3072, h=3072, rotY=-0.18, rimBoost=1.7,
                     fit=dict(names=HEAD, pad=0.42, shiftY=-0.14, elev=0.12)))
    jobs.append(dict(out=raw("icon_head"), clip="02_listening", t=2.4, w=2048, h=2048, rotY=-0.18, rimBoost=1.7,
                     fit=dict(names=HEAD, pad=0.06, shiftY=-0.02, elev=0.12)))
    render(jobs, tmp)

    os.makedirs(ART, exist_ok=True)
    for pose in PORTRAITS:
        down(Image.open(raw("p_" + pose)), 256).save(os.path.join(ART, f"buddy-{pose}.png"), optimize=True)
    for pose in HEROES:
        down(contact_shadow(Image.open(raw("h_" + pose))), 640).save(os.path.join(ART, f"buddy-{pose}-hero.png"), optimize=True)

    big = icon_body(Image.open(raw("icon_bust")))
    # in-app tile (34-72 pt): head crop with a little more air than the 16/32 px Dock sizes
    logo = icon_body(Image.open(raw("icon_head")), anchor_bottom=False, zoom=0.88, dx=0)
    down(logo, 256).save(os.path.join(ART, "buddy-logo.png"), optimize=True)
    menubar_glyph(18).save(os.path.join(ART, "menubar-glyph.png"), optimize=True)
    menubar_glyph(36).save(os.path.join(ART, "menubar-glyph@2x.png"), optimize=True)

    iconset = os.path.join(ICONS, "BroBuddy.iconset")
    shutil.rmtree(iconset, ignore_errors=True)
    os.makedirs(iconset)
    master = icon(big, CANVAS)
    for base in (16, 32, 128, 256, 512):
        for scale, suffix in ((1, ""), (2, "@2x")):
            px = base * scale
            im = small_icon(px) if px <= 32 else down(master, px)
            im.save(os.path.join(iconset, f"icon_{base}x{base}{suffix}.png"), optimize=True)
    subprocess.run(["iconutil", "-c", "icns", iconset, "-o", os.path.join(ICONS, "BroBuddy.icns")], check=True)
    master.save(os.path.join(ICONS, "BroBuddy-1024.png"), optimize=True)
    down(master, 256).save(os.path.join(ICONS, "BroBuddy-256.png"), optimize=True)
    if not keep:
        shutil.rmtree(tmp, ignore_errors=True)
    print("OK", ICONS, ART)


if __name__ == "__main__":
    main()
