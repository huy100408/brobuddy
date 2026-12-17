"""Browser HUD for computers without the native Mac app (Windows)."""

from __future__ import annotations

import base64
import hashlib
import re
from pathlib import Path

from fastapi import APIRouter, HTTPException, Request
from fastapi.responses import FileResponse

router = APIRouter(tags=["hud"])
_STATIC = Path(__file__).resolve().parent.parent / "static"
_PAGE = _STATIC / "hud.html"
_GLOBE = _STATIC / "globe.html"
_ASSETS = _STATIC / "hud"
_ASSET_NAME = re.compile(r"^[a-z0-9-_]+\.(js|css|mp3|jpg|png|md)$")
_TYPES = {"js": "text/javascript", "css": "text/css", "mp3": "audio/mpeg", "jpg": "image/jpeg", "png": "image/png",
          "md": "text/plain; charset=utf-8"}


def _inline_script_hashes(page: Path) -> str:
    """CSP hash sources for the page's inline <script> blocks, so 'unsafe-inline' is not needed."""
    html = page.read_text("utf-8")
    hashes = []
    for body in re.findall(r"<script>(.*?)</script>", html, flags=re.S):
        digest = base64.b64encode(hashlib.sha256(body.encode("utf-8")).digest()).decode()
        hashes.append(f"'sha256-{digest}'")
    return " ".join(hashes)


_SCRIPT_HASHES = _inline_script_hashes(_PAGE)


def hud_csp(host: str) -> str:
    # Host was already validated by the request guard, so it is safe to name here.
    sockets = f" ws://{host} wss://{host}" if host else ""
    return (f"default-src 'self'; script-src 'self' {_SCRIPT_HASHES}; style-src 'self' 'unsafe-inline'; "
            "img-src 'self' data: blob: https:; media-src 'self' data: blob:; "
            f"connect-src 'self'{sockets}; object-src 'none'; base-uri 'none'; form-action 'self'; "
            "frame-src 'self' https://www.youtube-nocookie.com; frame-ancestors 'none'")


# The globe runs CesiumJS from cdnjs inside <iframe sandbox="allow-scripts"> on the HUD,
# so it gets an opaque origin and only the hosts it needs: cdnjs and the ArcGIS tiles.
_CESIUM = "https://cdnjs.cloudflare.com"
_TILES = "https://services.arcgisonline.com"
GLOBE_CSP = (f"default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval' {_CESIUM}; "
             f"style-src 'unsafe-inline' {_CESIUM}; img-src data: blob: {_CESIUM} {_TILES}; "
             f"font-src {_CESIUM}; connect-src {_CESIUM} {_TILES} data: blob:; worker-src blob: {_CESIUM}; "
             "base-uri 'none'; form-action 'none'; frame-ancestors 'self'")


@router.get("/hud", include_in_schema=False)
async def hud_page(request: Request) -> FileResponse:
    # The page carries no secret: the launcher passes the server token in the
    # URL fragment, which never reaches this server or any other origin.
    return FileResponse(_PAGE, media_type="text/html", headers={
        "Cache-Control": "no-store",
        "Referrer-Policy": "no-referrer",
        "X-Frame-Options": "DENY",
        "X-Content-Type-Options": "nosniff",
        "Content-Security-Policy": hud_csp(request.headers.get("host", "")),
    })


@router.get("/hud/assets/{name}", include_in_schema=False)
async def hud_asset(name: str) -> FileResponse:
    # Public page modules and sounds only: a strict name pattern keeps paths inside the folder.
    if not _ASSET_NAME.match(name) or not (_ASSETS / name).is_file():
        raise HTTPException(status_code=404)
    return FileResponse(_ASSETS / name, media_type=_TYPES[name.rsplit(".", 1)[1]],
                        headers={"Cache-Control": "no-store", "X-Content-Type-Options": "nosniff"})


@router.get("/hud/globe", include_in_schema=False)
async def hud_globe() -> FileResponse:
    # Static page; the route to draw arrives in the query string and is parsed as numbers.
    return FileResponse(_GLOBE, media_type="text/html", headers={
        "Cache-Control": "no-store",
        "Referrer-Policy": "no-referrer",
        "X-Content-Type-Options": "nosniff",
        "Content-Security-Policy": GLOBE_CSP,
    })
