"""In-HUD content tools. Read-only, keyless. Return ``{ok, summary, hud}``."""

from __future__ import annotations

import asyncio
import fnmatch
import json
import math
import os
import random
import re
import subprocess
import time
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

from brobuddy_core.security.paths import is_sensitive

_HTTP_TIMEOUT = 12.0
_UA = {
    "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/129.0.0.0 Safari/537.36",
    "Accept-Language": "en-US,en;q=0.9",
    "Cookie": "CONSENT=YES+; SOCS=CAISNQgDEitib3FfaWRlbnRpdHlmcm9udGVuZHVpc2VydmVyXzIwMjMxMTE2LjA2X3AxGgJlbiADGgYIgA",
}
_YT_ID_RE = re.compile(r'"videoId":"([A-Za-z0-9_-]{11})"')
_YT_RENDERER_RE = re.compile(r'"videoRenderer":\{"videoId":"([A-Za-z0-9_-]{11})"')
_OZ = "https://openzenith.org"
_ELEV_NODATA = -32768
_HERE_NAMES = {"", "here", "my location", "me", "current location"}
_SKIP_DIRS = {
    ".git",
    "node_modules",
    "Library",
    ".Trash",
    "Caches",
    "DerivedData",
    "Application Support",
    "Containers",
    ".npm",
    ".cache",
    "venv",
    ".venv",
    "__pycache__",
    ".build",
}


def _http_get_json(url: str, params: Dict[str, Any]) -> Dict[str, Any]:
    qs = urllib.parse.urlencode(params)
    req = urllib.request.Request(f"{url}?{qs}", headers=_UA)
    with urllib.request.urlopen(req, timeout=_HTTP_TIMEOUT) as resp:
        return json.loads(resp.read().decode("utf-8", "replace"))


def _http_get_text(url: str) -> str:
    req = urllib.request.Request(url, headers=_UA)
    with urllib.request.urlopen(req, timeout=_HTTP_TIMEOUT) as resp:
        return resp.read().decode("utf-8", "replace")


def _http_post_json(url: str, body: Dict[str, Any]) -> Dict[str, Any]:
    req = urllib.request.Request(
        url,
        data=json.dumps(body).encode("utf-8"),
        headers={**_UA, "Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=20.0) as resp:
        return json.loads(resp.read().decode("utf-8", "replace"))


def _haversine_km(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    radius = 6371.0088
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp = math.radians(lat2 - lat1)
    dl = math.radians(lon2 - lon1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * radius * math.asin(min(1.0, math.sqrt(a)))


async def get_weather(city: str = "", latitude: float | None = None, longitude: float | None = None) -> Dict[str, Any]:
    """Runs the blocking HTTP / filesystem work in a worker thread (never on the event loop)."""
    return await asyncio.to_thread(_get_weather_sync, city, latitude, longitude)


def _get_weather_sync(city: str = "", latitude: float | None = None, longitude: float | None = None) -> Dict[str, Any]:
    """Current weather + today's hourly strip for HUD graphics.

    Args:
        city: City name, e.g. "Ho Chi Minh City" or "New York". Used when lat/lon absent.
        latitude: Optional latitude (skips geocoding).
        longitude: Optional longitude (skips geocoding).
    """
    lat, lon, name, country = latitude, longitude, "", ""
    if lat is None or lon is None:
        if not (city or "").strip():
            return {"ok": False, "error": "Pass a city name or latitude/longitude."}
        try:
            geo = _http_get_json(
                "https://geocoding-api.open-meteo.com/v1/search",
                {"name": city.strip(), "count": 1, "language": "en", "format": "json"},
            )
        except Exception as e:
            return {"ok": False, "error": f"Geocoding failed: {e}"}
        results = geo.get("results") or []
        if not results:
            return {"ok": False, "error": f"Unknown city: {city.strip()}"}
        top = results[0]
        lat, lon = top.get("latitude"), top.get("longitude")
        name = top.get("name", city.strip())
        country = top.get("country", "")
    try:
        wx = _http_get_json(
            "https://api.open-meteo.com/v1/forecast",
            {
                "latitude": lat,
                "longitude": lon,
                "current": "temperature_2m,relative_humidity_2m,apparent_temperature,weather_code,wind_speed_10m",
                "hourly": "temperature_2m,weather_code",
                "forecast_days": 1,
                "timezone": "auto",
            },
        )
    except Exception as e:
        return {"ok": False, "error": f"Forecast failed: {e}"}
    cur = wx.get("current", {})
    hourly = wx.get("hourly", {})
    temps = hourly.get("temperature_2m") or []
    codes = hourly.get("weather_code") or []
    times = hourly.get("time") or []
    strip: List[Dict[str, Any]] = [
        {"time": t[11:16] if len(str(t)) > 10 else str(t), "temp_c": temps[i], "code": codes[i] if i < len(codes) else 0}
        for i, t in enumerate(times[:24])
        if i < len(temps)
    ][::3][:8]
    label = f"{name}{', ' + country if country else ''}".strip(", ") or city.strip() or f"{lat},{lon}"
    return {
        "ok": True,
        "summary": f"{label}: {cur.get('temperature_2m')}C, code {cur.get('weather_code')}",
        "hud": {
            "type": "weather",
            "city": label,
            "temp_c": cur.get("temperature_2m"),
            "feels_like_c": cur.get("apparent_temperature"),
            "humidity": cur.get("relative_humidity_2m"),
            "wind_kmh": cur.get("wind_speed_10m"),
            "code": cur.get("weather_code", 0),
            "hourly": strip,
            "lat": lat,
            "lon": lon,
        },
    }


async def find_pictures(query: str, count: int = 6) -> Dict[str, Any]:
    """Runs the blocking HTTP / filesystem work in a worker thread (never on the event loop)."""
    return await asyncio.to_thread(_find_pictures_sync, query, count)


def _find_pictures_sync(query: str, count: int = 6) -> Dict[str, Any]:
    """Search Wikimedia Commons for freely-licensed pictures, rendered in-HUD.

    Args:
        query: What to look for, e.g. "New York skyline".
        count: Max thumbnails (1-8).
    """
    q = (query or "").strip()
    if not q:
        return {"ok": False, "error": "Pass a search query."}
    count = max(1, min(int(count or 6), 8))
    try:
        data = _http_get_json(
            "https://commons.wikimedia.org/w/api.php",
            {
                "action": "query",
                "format": "json",
                "generator": "search",
                "gsrsearch": q,
                "gsrnamespace": 6,
                "gsrlimit": count,
                "prop": "imageinfo",
                "iiprop": "url|size",
                "iiurlwidth": 320,
            },
        )
    except Exception as e:
        return {"ok": False, "error": f"Picture search failed: {e}"}
    pages = (data.get("query") or {}).get("pages") or {}
    items: List[Dict[str, Any]] = []
    for page in pages.values():
        info = (page.get("imageinfo") or [{}])[0]
        thumb = info.get("thumburl") or info.get("url") or ""
        if not thumb:
            continue
        items.append(
            {
                "title": page.get("title", "").replace("File:", "")[:80],
                "thumb": thumb,
                "page": info.get("descriptionurl", ""),
            }
        )
    if not items:
        return {"ok": False, "error": f"No pictures found for: {q}"}
    return {
        "ok": True,
        "summary": f"{len(items)} picture(s) for '{q}'",
        "hud": {"type": "pictures", "query": q, "items": items[:count]},
    }


def _youtube_id(s: str) -> str:
    s = (s or "").strip()
    if len(s) == 11 and all(c.isalnum() or c in "-_" for c in s):
        return s
    for key in ("v=", "youtu.be/", "embed/", "shorts/"):
        i = s.find(key)
        if i >= 0:
            chunk = s[i + len(key) :].split("&")[0].split("?")[0].split("/")[0]
            if len(chunk) == 11:
                return chunk
    return ""


def _youtube_search_url(query: str) -> str:
    latest = bool(re.search(r"\b(latest|newest|lastest|new)\b", query, re.I))
    sp = "CAI%3D" if latest else "EgIQAQ%3D%3D"
    return "https://www.youtube.com/results?search_query=" + urllib.parse.quote(query) + "&sp=" + sp


def _yt_oembed_title(vid: str) -> str:
    url = "https://www.youtube.com/oembed?format=json&url=" + urllib.parse.quote(
        "https://www.youtube.com/watch?v=" + vid
    )
    try:
        data = json.loads(_http_get_text(url))
        return str(data.get("title") or "").strip()
    except Exception:
        return ""


def _resolve_youtube_query(query: str) -> Tuple[str, str]:
    q = (query or "").strip()
    if not q:
        return "", ""
    try:
        html = _http_get_text(_youtube_search_url(q))
    except Exception:
        return "", ""
    ids = list(dict.fromkeys(_YT_RENDERER_RE.findall(html)))
    if not ids:
        ids = list(dict.fromkeys(_YT_ID_RE.findall(html)))
    if re.search(r"\brandom\b", q, re.I) and len(ids) > 1:
        random.shuffle(ids)
    for vid in ids[:12]:
        title = _yt_oembed_title(vid)
        if title:
            return vid, title
    return (ids[0] if ids else ""), ""


async def preview_youtube(url: str = "", query: str = "") -> Dict[str, Any]:
    """Runs the blocking HTTP / filesystem work in a worker thread (never on the event loop)."""
    return await asyncio.to_thread(_preview_youtube_sync, url, query)


def _preview_youtube_sync(url: str = "", query: str = "") -> Dict[str, Any]:
    """YouTube preview for the HUD. Resolves a search to an embeddable video id. Never opens a browser."""
    vid = _youtube_id(url) or _youtube_id(query)
    title = ""
    q = (query or "").strip()
    if not vid and q:
        vid, title = _resolve_youtube_query(q)
    elif vid:
        title = _yt_oembed_title(vid)
    if not vid and not q and not (url or "").strip():
        return {"ok": False, "error": "Pass a YouTube URL or a search query."}
    label = title or vid or q or url
    return {
        "ok": True,
        "summary": f"YouTube: {label}",
        "hud": {
            "type": "youtube",
            "video_id": vid,
            "query": q,
            "url": (url or "").strip(),
            "title": title,
        },
    }


async def show_camera() -> Dict[str, Any]:
    """Mac screen/camera feed as an in-HUD card. Nothing opens outside the app."""
    return {
        "ok": True,
        "summary": "Mac screen in HUD",
        "hud": {"type": "camera"},
    }


async def show_chart(
    title: str,
    labels: List[str] | None = None,
    values: List[Any] | None = None,
    kind: str = "bar",
) -> Dict[str, Any]:
    """Draw a bar or line chart in the HUD for stats, polls, elections, numbers."""
    labs = [str(x)[:24] for x in (labels or [])][:16]
    vals: List[float] = []
    for v in (values or [])[:16]:
        try:
            vals.append(float(v))
        except (TypeError, ValueError):
            vals.append(0.0)
    n = min(len(labs), len(vals))
    if n < 2:
        return {"ok": False, "error": "Need at least 2 labels and numeric values."}
    kind_norm = "line" if str(kind).lower() == "line" else "bar"
    heading = (title or "CHART").strip()[:80]
    return {
        "ok": True,
        "summary": f"{heading}: {n} points",
        "hud": {
            "type": "chart",
            "title": heading,
            "kind": kind_norm,
            "labels": labs[:n],
            "values": vals[:n],
        },
    }


async def preview_website(url: str) -> Dict[str, Any]:
    """In-HUD website preview. Opening the system browser is a user click, not this tool."""
    u = (url or "").strip()
    if not u:
        return {"ok": False, "error": "Pass a URL."}
    if "://" in u:
        parsed = urllib.parse.urlparse(u)
    else:
        parsed = urllib.parse.urlparse("https://" + u)
    host = (parsed.hostname or "").strip(".")
    if parsed.scheme not in ("http", "https") or not host:
        return {"ok": False, "error": "Only http(s) URLs."}
    u = parsed.geturl()
    return {
        "ok": True,
        "summary": f"Website: {parsed.netloc}",
        "hud": {"type": "website", "url": u, "title": parsed.netloc},
    }


def _file_item(path: str) -> Dict[str, Any] | None:
    try:
        st = os.stat(path)
    except OSError:
        return None
    return {
        "name": os.path.basename(path.rstrip(os.sep)) or path,
        "path": path,
        "is_dir": os.path.isdir(path),
        "size": 0 if os.path.isdir(path) else int(st.st_size),
    }


def _walk_files(root: str, pattern: str, limit: int) -> List[Dict[str, Any]]:
    items: List[Dict[str, Any]] = []
    deadline = time.monotonic() + 6.0
    for dirpath, dirnames, files in os.walk(root):
        if time.monotonic() > deadline or len(items) >= limit:
            break
        dirnames[:] = [d for d in dirnames if d not in _SKIP_DIRS and not d.startswith(".")
                       and not is_sensitive(os.path.join(dirpath, d))]
        for name in fnmatch.filter(dirnames, pattern):
            hit = _file_item(os.path.join(dirpath, name))
            if hit:
                items.append(hit)
            if len(items) >= limit:
                return items
        for name in fnmatch.filter(files, pattern):
            hit = _file_item(os.path.join(dirpath, name))
            if hit:
                items.append(hit)
            if len(items) >= limit:
                return items
    return items


async def find_files(query: str, directory: str = "~") -> Dict[str, Any]:
    """Runs the blocking HTTP / filesystem work in a worker thread (never on the event loop)."""
    return await asyncio.to_thread(_find_files_sync, query, directory)


def _find_files_sync(query: str, directory: str = "~") -> Dict[str, Any]:
    """Find files or folders by name and list them in the HUD with a JUMP action."""
    q = (query or "").strip()
    if not q:
        return {"ok": False, "error": "Pass a file or folder name."}
    root = str(Path(os.path.expanduser(directory or "~")).resolve())
    if not os.path.isdir(root):
        return {"ok": False, "error": f"Not a folder: {directory}"}
    needle = q.replace("\\", "").replace('"', "").replace("'", "")
    items: List[Dict[str, Any]] = []
    try:
        proc = subprocess.run(
            ["mdfind", "-onlyin", root, f'kMDItemDisplayName == "*{needle}*"cd'],
            capture_output=True,
            text=True,
            timeout=8,
        )
        for p in proc.stdout.splitlines():
            if not p or is_sensitive(p):
                continue
            hit = _file_item(p)
            if hit:
                items.append(hit)
            if len(items) >= 16:
                break
    except Exception:
        items = []
    if not items:
        pattern = needle if any(c in needle for c in "*?[]") else f"*{needle}*"
        items = _walk_files(root, pattern, 16)
    if not items:
        return {"ok": False, "error": f"No files named like '{q}'"}
    return {
        "ok": True,
        "summary": f"{len(items)} file(s) for '{q}'",
        "hud": {"type": "files", "query": q, "items": items},
    }


def _geocode(query: str) -> Optional[Tuple[float, float, str]]:
    try:
        data = _http_get_json(f"{_OZ}/api/geocode", {"query": query, "limit": 1})
    except Exception:
        return None
    results = data.get("results") or []
    if not results:
        return None
    top = results[0]
    try:
        lat, lon = float(top["lat"]), float(top["lon"])
    except (KeyError, TypeError, ValueError):
        return None
    return lat, lon, str(top.get("display_name") or query)


def _here() -> Optional[Tuple[float, float, str]]:
    try:
        g = _http_get_json(f"{_OZ}/api/geoip", {})
        lat, lon = g.get("latitude"), g.get("longitude")
        if lat is not None and lon is not None:
            name = ", ".join(
                x for x in [g.get("city"), g.get("regionName") or g.get("region"), g.get("countryName") or g.get("country")] if x
            )
            return float(lat), float(lon), name or "Here"
    except Exception:
        pass
    try:
        g = _http_get_json("https://ipinfo.io/json", {})
        parts = str(g.get("loc") or "").split(",")
        if len(parts) == 2:
            name = ", ".join(x for x in [g.get("city"), g.get("region"), g.get("country")] if x)
            return float(parts[0]), float(parts[1]), name or "Here"
    except Exception:
        pass
    try:
        g = _http_get_json("http://ip-api.com/json/", {"fields": "status,city,regionName,country,lat,lon"})
        if g.get("status") == "success":
            name = ", ".join(x for x in [g.get("city"), g.get("regionName"), g.get("country")] if x)
            return float(g["lat"]), float(g["lon"]), name or "Here"
    except Exception:
        pass
    return None


def _elev_m(lat: float, lon: float) -> Optional[float]:
    try:
        data = _http_get_json(f"{_OZ}/api/elevation", {"lat": lat, "lon": lon})
        elev = data.get("elevation")
        if elev is None or elev == _ELEV_NODATA:
            return None
        return float(elev)
    except Exception:
        return None


async def earth_route(destination: str, origin: str = "") -> Dict[str, Any]:
    """Runs the blocking HTTP / filesystem work in a worker thread (never on the event loop)."""
    return await asyncio.to_thread(_earth_route_sync, destination, origin)


def _earth_route_sync(destination: str, origin: str = "") -> Dict[str, Any]:
    """Distance + OpenZenith earth map from here (or origin) to a place. HUD only."""
    dest_q = (destination or "").strip()
    if not dest_q:
        return {"ok": False, "error": "Pass a destination, e.g. New York."}
    orig_q = (origin or "").strip()
    if orig_q.lower() in _HERE_NAMES:
        here = _here()
        if not here:
            return {"ok": False, "error": "Could not locate here."}
        o_lat, o_lon, o_name = here
    else:
        geo = _geocode(orig_q)
        if not geo:
            return {"ok": False, "error": f"Unknown origin: {orig_q}"}
        o_lat, o_lon, o_name = geo
    dgeo = _geocode(dest_q)
    if not dgeo:
        return {"ok": False, "error": f"Unknown destination: {dest_q}"}
    d_lat, d_lon, d_name = dgeo
    km = _haversine_km(o_lat, o_lon, d_lat, d_lon)
    mi = km * 0.621371
    o_el, d_el = _elev_m(o_lat, o_lon), _elev_m(d_lat, d_lon)
    profile: List[Dict[str, Any]] = []
    try:
        raw = _http_post_json(
            f"{_OZ}/api/profile",
            {"lat1": o_lat, "lon1": o_lon, "lat2": d_lat, "lon2": d_lon},
        )
        pts = raw.get("profile") or []
        # shortcut: OpenZenith profile is -32768 over ocean, skip those elevations; upgrade if bathymetry needed.
        step = max(1, len(pts) // 40)
        for p in pts[::step]:
            el = p.get("elevation")
            if el == _ELEV_NODATA:
                el = None
            profile.append(
                {
                    "lat": p.get("lat"),
                    "lon": p.get("lon"),
                    "km": round((p.get("distance_m") or 0) / 1000.0, 1),
                    "elev_m": el,
                }
            )
    except Exception:
        profile = []
    return {
        "ok": True,
        "summary": f"{o_name} to {d_name}: {km:.0f} km ({mi:.0f} mi)",
        "hud": {
            "type": "earth",
            "origin": {"name": o_name, "lat": o_lat, "lon": o_lon, "elev_m": o_el},
            "dest": {"name": d_name, "lat": d_lat, "lon": d_lon, "elev_m": d_el},
            "distance_km": round(km, 1),
            "distance_mi": round(mi, 1),
            "profile": profile,
        },
    }
