#!/usr/bin/env python3
"""Build BroBuddy.dmg: drag BroBuddy into Applications, open it, setup finishes online.

Usage: .venv312/bin/python tools/build_dmg.py <output.dmg> <payload.tar.gz>
Needs dmgbuild and Pillow (both in .venv312) and swiftc. No Finder scripting, so it runs headless.

The BroBuddy.app in the dmg is a starter (tools/dmg_starter.swift) carrying the whole
BroBuddy package: payload.tar.gz holds BroBuddy/ and its Python wheels (built by
scripts/build_release.py). Opened from Applications it installs the server, the
brobuddy command and the real app from that payload in a progress window
(tools/dmg_setup.sh -> scripts/brobuddy install-package); only Python 3.12 comes from
Homebrew when missing. Opened from the disk image it asks to be
dragged to Applications first.
"""
from __future__ import annotations

import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont

REPO = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO / "brobuddy-core/src"))
from brobuddy_core.branding import env  # noqa: E402  BROBUDDY_* with JARVIS_* fallback
ICNS = REPO / "brobuddy-ios/Assets/Icons/BroBuddy.icns"
LOGO = REPO / "brobuddy-ios/Assets/Icons/BroBuddy-1024.png"

W, H = 660, 420            # window content size in points
APP_XY = (170, 200)        # icon centers in points
APPS_XY = (490, 200)
ICON = 128

STARTER_SRC = REPO / "tools/dmg_starter.swift"
SETUP_SH = REPO / "tools/dmg_setup.sh"


def font(size: int, weight: str = "regular") -> ImageFont.FreeTypeFont:
    path = "/System/Library/Fonts/SFNS.ttf"
    f = ImageFont.truetype(path, size)
    try:
        f.set_variation_by_name({"bold": "Bold", "semibold": "Semibold", "medium": "Medium"}.get(weight, "Regular"))
    except Exception:
        pass
    return f


def background(scale: int) -> Image.Image:
    w, h = W * scale, H * scale
    s = lambda v: int(v * scale)  # noqa: E731

    # Radial navy gradient from the logo kit: #0d2a36 center to #080d1a edge.
    img = Image.radial_gradient("L").resize((w, h), Image.BICUBIC)
    inner, outer = (13, 42, 54), (8, 13, 26)
    base = Image.merge("RGB", [img.point(lambda v, a=a, b=b: a + (b - a) * min(v * 1.15, 255) / 255)
                               for a, b in zip(inner, outer)])
    d = ImageDraw.Draw(base, "RGBA")

    # Faint particle field, echoing the logo.
    import random
    rnd = random.Random(7)
    for _ in range(140):
        x, y, r = rnd.uniform(0, w), rnd.uniform(0, h), rnd.uniform(.4, 1.4) * scale
        d.ellipse((x - r, y - r, x + r, y + r), fill=(115, 233, 255, rnd.randint(18, 70)))

    # Title.
    d.text((w / 2, s(52)), "Install BroBuddy", font=font(s(26), "semibold"), fill=(255, 255, 255), anchor="mm")
    d.text((w / 2, s(82)), "Drag BroBuddy into the Applications folder", font=font(s(14)),
           fill=(163, 196, 210), anchor="mm")

    # Glowing arrow between the two icons.
    glow = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    g = ImageDraw.Draw(glow)
    y = s(APP_XY[1])
    x0, x1 = s(APP_XY[0] + ICON / 2 + 26), s(APPS_XY[0] - ICON / 2 - 26)
    for width, alpha in ((s(10), 70), (s(3), 255)):
        g.line((x0, y, x1 - s(6), y), fill=(115, 233, 255, alpha), width=width)
        g.line((x1 - s(16), y - s(13), x1, y, x1 - s(16), y + s(13)), fill=(115, 233, 255, alpha),
               width=width, joint="curve")
    base.paste(glow.filter(ImageFilter.GaussianBlur(s(4))), (0, 0), glow.filter(ImageFilter.GaussianBlur(s(4))))
    base.paste(glow, (0, 0), glow)

    # Label plates: mid-tone so Finder's black (light mode) or white (dark mode) label stays legible.
    for cx, label in ((APP_XY[0], "BroBuddy"), (APPS_XY[0], "Applications")):
        top = s(APP_XY[1] + ICON / 2 + 6)
        d.rounded_rectangle((s(cx - 62), top, s(cx + 62), top + s(22)), radius=s(11), fill=(108, 149, 163, 255))

    # Footer steps.
    steps = "Then open BroBuddy from Applications. It sets itself up in about 2 minutes."
    d.text((w / 2, s(326)), steps, font=font(s(12.5)), fill=(200, 222, 230), anchor="mm")
    note = "If macOS says it can't check BroBuddy: System Settings > Privacy & Security > Open Anyway."
    d.text((w / 2, s(350)), note, font=font(s(11)), fill=(120, 150, 162), anchor="mm")
    d.line((s(60), s(300), w - s(60), s(300)), fill=(115, 233, 255, 40), width=max(1, scale))
    return base


def starter_app(dest: Path, payload: Path) -> Path:
    app = dest / "BroBuddy.app"
    (app / "Contents/MacOS").mkdir(parents=True)
    (app / "Contents/Resources").mkdir()
    subprocess.run(["swiftc", "-O", "-swift-version", "5", "-target", "arm64-apple-macos13",
                    "-o", str(app / "Contents/MacOS/BroBuddySetup"), str(STARTER_SRC)],
                   check=True, capture_output=True, text=True)
    shutil.copy2(SETUP_SH, app / "Contents/Resources/setup.sh")
    shutil.copy2(payload, app / "Contents/Resources/payload.tar.gz")
    shutil.copy2(ICNS, app / "Contents/Resources/BroBuddy.icns")
    with open(app / "Contents/Info.plist", "wb") as f:
        plistlib.dump({
            "CFBundleDevelopmentRegion": "en",
            "CFBundleDisplayName": "BroBuddy",
            "CFBundleExecutable": "BroBuddySetup",
            "CFBundleIdentifier": "com.jarvis.autonomous.mac",
            "CFBundleIconFile": "BroBuddy",
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleName": "BroBuddy",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0.0",
            "CFBundleVersion": "1",
            "LSMinimumSystemVersion": "13.3",
            "NSHighResolutionCapable": True,
        }, f)
    (app / "Contents/PkgInfo").write_text("APPL????")
    subprocess.run(["codesign", *sign_args(), "--force", str(app)], check=True, capture_output=True)
    return app


def sign_args() -> list[str]:
    """Developer ID (hardened runtime + secure timestamp) when the release Mac has it, else ad hoc.

    BROBUDDY_DEVELOPER_ID = "Developer ID Application: <name> (<team>)"
    BROBUDDY_SIGNING_KEYCHAIN = keychain holding that identity (optional)
    (the pre-rename JARVIS_* names still work)
    """
    identity = env("DEVELOPER_ID") or ""
    if not identity:
        return ["-s", "-"]
    args = ["-s", identity, "--options", "runtime", "--timestamp"]
    keychain = env("SIGNING_KEYCHAIN") or ""
    return args + (["--keychain", keychain] if keychain else [])


def notarize(dmg: Path) -> None:
    """Sign the disk image, have Apple notarize it and staple the ticket, so a browser
    download opens with Apple's normal "downloaded from the Internet" prompt.

    Needs BROBUDDY_DEVELOPER_ID plus an App Store Connect API key:
    BROBUDDY_NOTARY_KEY (.p8 path), BROBUDDY_NOTARY_KEY_ID, BROBUDDY_NOTARY_ISSUER.
    """
    if not env("DEVELOPER_ID"):
        return
    subprocess.run(["codesign", *sign_args(), "--force", str(dmg)], check=True, capture_output=True)
    key = env("NOTARY_KEY") or ""
    if not key:
        print("signed but NOT notarized: set BROBUDDY_NOTARY_KEY/_KEY_ID/_ISSUER", file=sys.stderr)
        return
    result = subprocess.run(["xcrun", "notarytool", "submit", str(dmg), "--wait", "--output-format", "json",
                             "--key", key, "--key-id", env("NOTARY_KEY_ID") or "",
                             "--issuer", env("NOTARY_ISSUER") or ""],
                            capture_output=True, text=True)
    status = json.loads(result.stdout or "{}").get("status")
    if status != "Accepted":
        sys.exit(f"notarization failed ({status}): {result.stdout[-800:]} {result.stderr[-400:]}")
    subprocess.run(["xcrun", "stapler", "staple", str(dmg)], check=True, capture_output=True)


def main() -> None:
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    import dmgbuild

    out = Path(sys.argv[1]).resolve()
    out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        app = starter_app(tmp, Path(sys.argv[2]).resolve())
        background(1).save(tmp / "bg.png")
        background(2).save(tmp / "bg@2x.png")
        subprocess.run(["tiffutil", "-cathidpicheck", tmp / "bg.png", tmp / "bg@2x.png",
                        "-out", tmp / "bg.tiff"], check=True, capture_output=True)
        out.unlink(missing_ok=True)
        dmgbuild.build_dmg(str(out), "BroBuddy", settings={
            "format": "UDZO",
            "files": [str(app)],
            "symlinks": {"Applications": "/Applications"},
            "icon": str(ICNS),
            "background": str(tmp / "bg.tiff"),
            "window_rect": ((200, 120), (W, H)),
            "default_view": "icon-view",
            "show_status_bar": False, "show_tab_view": False, "show_toolbar": False,
            "show_pathbar": False, "show_sidebar": False,
            "icon_size": ICON,
            "text_size": 13,
            "icon_locations": {"BroBuddy.app": APP_XY, "Applications": APPS_XY},
        })
    notarize(out)
    print(f"Wrote {out}")


if __name__ == "__main__":
    main()
