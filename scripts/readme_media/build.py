#!/usr/bin/env python3
"""Rebuild every README GIF (+ mp4) in docs/assets from our own assets, deterministically.

1. Renders the app's real cards with the SwiftUI snapshot harness (DEBUG `--render-snapshots`,
   `readme-` scenes in ReadmeSnapshotScenes.swift plus a few existing scenes).
2. Renders frames with the real 3D BroBuddy (companion page, render_frames.mjs) composited over
   those cards (scenes.mjs).
3. Encodes GIF (palettegen/paletteuse) and mp4 with ffmpeg; writes contact sheets for review.

    PLAYWRIGHT_DIR=.../node_modules/playwright python3 scripts/readme_media/build.py [--skip-swift]
        [--only guide-me,safety] [--work DIR] [--sheets DIR]

Needs: Xcode Swift toolchain, Node + Playwright + Google Chrome (WebGL), ffmpeg, Pillow.
The hero GIF (brobuddy-hero.gif) is brobuddy-ios/scripts/companion3d/hero.mjs.
"""
import argparse
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

from PIL import Image, ImageChops, ImageSequence

REPO = Path(__file__).resolve().parents[2]
IOS = REPO / "brobuddy-ios"
ASSETS = REPO / "docs" / "assets"
MAX_GIF = 2 * 1024 * 1024
# Existing snapshot scenes used as backgrounds, with a crop in points (None: the whole image).
SCENES = {
    "readme-": None,
    "island-tool-running-light": (100, 14, 420, 64),
    "island-stopped-light": (100, 14, 420, 64),
    "wave3-home-document-light": None,
}
CROPS = {"readme-approval": (40, 64, 600, 456)}  # the modal card without most of its scrim
GIFS = ["brobuddy-wave", "guide-me", "three-modes", "reminders", "documents", "safety", "english-vietnamese"]


def run(cmd, **kw):
    print("+", " ".join(str(c) for c in cmd), flush=True)
    return subprocess.run(cmd, check=True, **kw)


def snapshots(work: Path, skip_swift: bool) -> None:
    if not skip_swift:
        run(["swift", "build"], cwd=IOS, env={k: v for k, v in os.environ.items() if k != "PYTHONPATH"})
    products = IOS / ".build/out/Products/Debug"
    if not (products / "BroBuddyApp").exists():
        products = IOS / ".build/debug"
    env = {**os.environ, "DYLD_FRAMEWORK_PATH": str(products)}
    for prefix in SCENES:
        run(["./BroBuddyApp", "--render-snapshots", str(work), prefix], cwd=products, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def parts_json(work: Path) -> None:
    """parts.json: per card, its file, canvas size and the bbox of what to show, all in points."""
    parts = {}
    for png in sorted(work.glob("*.png")):
        name = png.stem
        scene = next((p for p in SCENES if name.startswith(p)), None)
        if scene is None:
            continue
        im = Image.open(png)
        w, h = im.size[0] / 2, im.size[1] / 2
        if name in CROPS or SCENES.get(scene):
            bbox = CROPS.get(name) or SCENES[scene]
        elif im.mode == "RGBA" and scene == "readme-":
            box = im.getchannel("A").point(lambda a: 255 if a > 8 else 0).getbbox() or (0, 0, *im.size)
            bbox = tuple(v / 2 for v in box)
        else:
            bbox = (0, 0, w, h)
        parts[name] = {"file": png.name, "w": w, "h": h, "bbox": bbox}
    (work / "parts.json").write_text(json.dumps(parts, indent=1))


def frames(work: Path, out: Path, only: list[str]) -> dict:
    env = {**os.environ, "README_PARTS": str(work), "README_FRAMES": str(out), "README_ONLY": ",".join(only)}
    run(["node", str(IOS / "scripts/companion3d/render_frames.mjs"), str(REPO / "scripts/readme_media/scenes.mjs"), "512"], env=env)
    return json.loads((out / "meta.json").read_text())


def encode(name: str, m: dict, src: Path) -> None:
    inp = ["-y", "-loglevel", "error", "-framerate", str(m["fps"]), "-i", str(src / name / "f%04d.png")]
    w = m["width"]
    if m["transparent"]:
        vf = (f"scale={w}:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=128:reserve_transparent=1:stats_mode=diff[p];"
              "[b][p]paletteuse=dither=bayer:bayer_scale=4:alpha_threshold=128:diff_mode=rectangle")
    else:
        vf = (f"scale={w}:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=200:stats_mode=diff[p];"
              "[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle")
    run(["ffmpeg", *inp, "-vf", vf, "-loop", "0", str(ASSETS / f"{name}.gif")])
    # The mp4 (2x, crisper) is for players that prefer video; transparency flattened onto white.
    flat = "format=rgba,geq=r='r(X,Y)*alpha(X,Y)/255+255-alpha(X,Y)':g='g(X,Y)*alpha(X,Y)/255+255-alpha(X,Y)':b='b(X,Y)*alpha(X,Y)/255+255-alpha(X,Y)'," if m["transparent"] else ""
    run(["ffmpeg", *inp, "-vf", f"{flat}scale={w * 2}:-2:flags=lanczos,format=yuv420p", "-c:v", "libx264", "-crf", "24",
         "-preset", "slow", "-movflags", "+faststart", str(ASSETS / f"{name}.mp4")])


def contact_sheet(name: str, sheets: Path) -> Path:
    """Eight evenly spaced frames of the encoded GIF (what GitHub shows), on light and dark."""
    gif = Image.open(ASSETS / f"{name}.gif")
    all_frames = [f.convert("RGBA") for f in ImageSequence.Iterator(gif)]
    picks = [all_frames[round(i * (len(all_frames) - 1) / 7)] for i in range(8)]
    fw, fh = picks[0].size
    sheet = Image.new("RGB", (fw * 4 + 30, (fh + 10) * 4), "white")
    for row, bg in enumerate([(255, 255, 255), (13, 17, 23)]):
        for i, f in enumerate(picks):
            tile = Image.new("RGBA", f.size, bg + (255,))
            tile.alpha_composite(f)
            sheet.paste(tile.convert("RGB"), ((i % 4) * (fw + 10), (row * 2 + i // 4) * (fh + 10)))
    path = sheets / f"{name}-sheet.png"
    sheet.save(path)
    return path


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--skip-swift", action="store_true", help="reuse the last Debug build")
    ap.add_argument("--only", default="", help="comma-separated GIF names")
    ap.add_argument("--work", type=Path, help="snapshot + frame dir (default: a temp dir)")
    ap.add_argument("--sheets", type=Path, help="write contact sheets here")
    a = ap.parse_args()
    only = [n for n in a.only.split(",") if n]
    work = a.work or Path(tempfile.mkdtemp(prefix="readme-media-"))
    snaps, out = work / "snaps", work / "frames"
    snaps.mkdir(parents=True, exist_ok=True)
    out.mkdir(parents=True, exist_ok=True)
    snapshots(snaps, a.skip_swift)
    parts_json(snaps)
    meta = frames(snaps, out, only)
    ASSETS.mkdir(parents=True, exist_ok=True)
    ok = True
    for name in GIFS:
        if only and name not in only:
            continue
        m = meta[name]
        if not m["seam"]:  # byte-different can still be invisible (camera ease rounding): allow 8/255
            d = ImageChops.difference(*(Image.open(out / name / f).convert("RGBA") for f in ("f0000.png", "_seam.png")))
            m["seam"] = max(hi for _lo, hi in d.getextrema()) <= 8
        encode(name, m, out)
        size = (ASSETS / f"{name}.gif").stat().st_size
        ok &= size <= MAX_GIF and m["seam"]
        sheet = contact_sheet(name, a.sheets) if a.sheets else ""
        print(f"{name}.gif {size / 1e6:.2f} MB  {m['frames'] / m['fps']:.1f} s  seam {'ok' if m['seam'] else 'DIFFERS'}  {sheet}")
    total = sum(f.stat().st_size for f in ASSETS.iterdir())
    print(f"docs/assets total {total / 1e6:.1f} MB")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
