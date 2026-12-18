"""Numbered controls (set-of-marks) from the accessibility tree of the window the user looks at.

The model answers with a control id; the position always comes from accessibility and is re-checked
right before pointing (a moved or relabelled control is stale and refused). When the model can only
give screenshot coordinates, the target is labelled ``best_guess`` and verified by an AX hit-test.
"""
from __future__ import annotations

import asyncio
import base64
import io
import time
from dataclasses import dataclass, field, replace
from typing import Any, Awaitable, Callable, Dict, List, Optional

from brobuddy_core.security import sensitive as _sensitive
from brobuddy_core.tools import pointer as _pointer

CAP = 80
ROW_BAND = 12  # points: controls within one band read left to right
MOVED_LIMIT = 6.0  # points a control may shift between pick and point before it counts as stale
_ROLES = _pointer.ACTIONABLE_ROLES | {"AXRow"}


@dataclass
class Control:
    id: int
    role: str
    label: str
    x: float
    y: float
    width: float
    height: float
    path: str = ""

    def rect(self) -> Dict[str, float]:
        return {"x": self.x, "y": self.y, "width": self.width, "height": self.height}

    def center(self) -> Dict[str, float]:
        return {"x": self.x + self.width / 2, "y": self.y + self.height / 2}

    def descriptor(self) -> Dict[str, str]:
        return {"role": self.role, "label": self.label, "path": self.path}


@dataclass
class Snapshot:
    controls: List[Control]
    image_base64: Optional[str] = None
    mime_type: str = "image/jpeg"
    geometry: Optional[Dict[str, Any]] = None  # pointer geometry of the screenshot (image px <-> points)
    app: str = ""
    bundle_id: str = ""
    extra: Dict[str, Any] = field(default_factory=dict)

    def by_id(self, control_id: Any) -> Optional[Control]:
        if isinstance(control_id, bool) or not isinstance(control_id, int):
            return None
        return next((c for c in self.controls if c.id == control_id), None)


def _label(node: Dict[str, Any], child_text: Dict[int, str]) -> str:
    for key in ("title", "description"):
        if isinstance(node.get(key), str) and node[key].strip():
            return node[key]
    if node.get("role") == "AXButton" and isinstance(node.get("value"), str) and node["value"].strip():
        return node["value"]
    return child_text.get(id(node)) or node.get("help") or node.get("identifier") or ""


def build_controls(nodes: List[Dict[str, Any]], cap: int = CAP) -> List[Control]:
    """Visible, actionable, labelled, non-sensitive controls in reading order, numbered from 1.
    ``nodes`` are pointer._walk dicts already marked by pointer.mark_visible (``rejected``)."""
    child_text: Dict[int, str] = {}
    for node in nodes:
        control = node.get("control")
        text = node.get("title") or node.get("value") or node.get("description")
        if control is not None and node.get("role") in ("AXStaticText", "AXHeading") and isinstance(text, str) \
                and text.strip() and not _pointer._node_sensitive(node):
            child_text.setdefault(id(control), text)
    found, seen = [], set()
    for node in nodes:
        role = node.get("role") or ""
        width, height = node.get("width") or 0, node.get("height") or 0
        if (role not in _ROLES or node.get("rejected") or node.get("occluded") or _pointer._node_sensitive(node)
                or not 0 < width <= _pointer.MAX_TARGET_SIDE or not 0 < height <= _pointer.MAX_TARGET_SIDE):
            continue
        label = _pointer._clean(_label(node, child_text), 80).strip()
        if not label or _sensitive.is_sensitive_text(label) or _sensitive.looks_like_secret_value(label):
            continue
        key = (role, round(node["x"]), round(node["y"]))
        if key in seen:
            continue
        seen.add(key)
        found.append(Control(0, role, label, float(node["x"]), float(node["y"]), float(width), float(height),
                             str(node.get("path") or "")[:400]))
    found.sort(key=lambda c: (int(c.y // ROW_BAND), c.x))
    found = found[:max(0, cap)]
    for index, control in enumerate(found, 1):
        control.id = index
    return found


def format_controls(controls: List[Control]) -> str:
    """Compact list for the model: one line per control."""
    lines = [f"[{c.id}] {c.role.removeprefix('AX').lower()} \"{c.label}\"" for c in controls]
    return "\n".join(lines) or "(no labelled controls found)"


def to_image(geometry: Dict[str, Any], gx: float, gy: float):
    return ((gx - geometry["origin_x"]) / geometry["screen_width"] * geometry["image_width"],
            (gy - geometry["origin_y"]) / geometry["screen_height"] * geometry["image_height"])


def to_global(geometry: Dict[str, Any], ix: float, iy: float):
    return (geometry["origin_x"] + ix / geometry["image_width"] * geometry["screen_width"],
            geometry["origin_y"] + iy / geometry["image_height"] * geometry["screen_height"])


def mark_image(image_base64: str, controls: List[Control], geometry: Dict[str, Any]) -> str:
    """A copy of the screenshot (for the model only, never the user's screen) with small numbered tags."""
    from PIL import Image, ImageDraw
    image = Image.open(io.BytesIO(base64.b64decode(image_base64))).convert("RGB")
    draw = ImageDraw.Draw(image)
    for control in controls:
        x, y = to_image(geometry, control.x, control.y)
        if not (0 <= x < image.width and 0 <= y < image.height):
            continue
        tag = str(control.id)
        box = (x, y, x + 7 * len(tag) + 4, y + 12)
        draw.rectangle(box, fill=(230, 30, 120))
        draw.text((x + 2, y), tag, fill=(255, 255, 255))
    out = io.BytesIO()
    image.save(out, "JPEG", quality=70)
    return base64.b64encode(out.getvalue()).decode("ascii")


def recheck(picked: Control, fresh: List[Control]) -> Optional[Control]:
    """The same control in a fresh snapshot, or None when it moved, changed label or vanished (stale)."""
    for control in fresh:
        if control.role == picked.role and control.label == picked.label and (
                not picked.path or control.path == picked.path) \
                and abs(control.x - picked.x) <= MOVED_LIMIT and abs(control.y - picked.y) <= MOVED_LIMIT:
            return control
    return None


def find(descriptor: Dict[str, Any], fresh: List[Control]) -> Optional[Control]:
    """A saved control descriptor (role + label + path) in a fresh snapshot: same path first, else the
    only control with that role and label. Ambiguous or missing is None (a miss)."""
    role, label = str(descriptor.get("role") or ""), str(descriptor.get("label") or "").casefold()
    matches = [c for c in fresh if c.role == role and c.label.casefold() == label]
    exact = [c for c in matches if descriptor.get("path") and c.path == descriptor.get("path")]
    if exact:
        return exact[0]
    return matches[0] if len(matches) == 1 else None


HitTest = Callable[[float, float], Awaitable[Optional[Dict[str, Any]]]]


async def best_guess(geometry: Optional[Dict[str, Any]], point: Any, label: str, hit_test: HitTest) -> Optional[Dict[str, Any]]:
    """Target from screenshot pixels, checked by an AX hit-test. None when invalid or a private field."""
    if not geometry or not isinstance(point, (list, tuple)) or len(point) != 2:
        return None
    ix, iy = point
    if any(isinstance(v, bool) or not isinstance(v, (int, float)) for v in (ix, iy)):
        return None
    if not (0 <= ix < geometry["image_width"] and 0 <= iy < geometry["image_height"]):
        return None
    gx, gy = to_global(geometry, float(ix), float(iy))
    hit = await hit_test(gx, gy)
    if hit and hit.get("sensitive"):
        return None
    labels = (hit or {}).get("labels") or []
    return {"label": _pointer._clean(labels[0] if labels else label, 80), "role": (hit or {}).get("role", ""),
            "confidence": "best_guess", "rect": {"x": gx - 16, "y": gy - 16, "width": 32.0, "height": 32.0},
            "point": {"x": gx, "y": gy}}


def control_target(control: Control) -> Dict[str, Any]:
    return {"label": control.label, "role": control.role, "confidence": "confirmed", "rect": control.rect(),
            "point": control.center()}


CACHE_MAX_AGE = 3.0  # seconds a cached read may be reused while the screen watcher saw no change


class MacControls:
    """Real backend: AX walk + display capture via the pointer module. Every call is time-bounded.
    With a running screen watcher (``watcher``), a read is reused while the front window (pid, frame,
    BroBuddy windows in front) and the watcher's change counter are the same, for CACHE_MAX_AGE."""

    def __init__(self, watcher: Any = None) -> None:
        self.watcher = watcher
        self._cache: Optional[tuple] = None  # (key, taken_at, controls, app)
        self.hits = 0

    def _key(self, scan: tuple) -> Optional[tuple]:
        watcher = self.watcher
        if watcher is None or not getattr(watcher, "running", False) or scan[0] is None:
            return None  # no change signal: always read fresh (the fast loop polls for changes)
        return (scan[0], tuple(scan[1] or ()), tuple(tuple(r) for r in scan[2]), watcher.seq)

    def read(self, scan: tuple, collect: Callable[[tuple], tuple], now: float):
        """(controls, app) for the window in ``scan``; ``collect(scan)`` walks it on a miss."""
        key = self._key(scan)
        cached = self._cache
        if key is not None and cached is not None and cached[0] == key and now - cached[1] < CACHE_MAX_AGE:
            self.hits += 1
            return [replace(c) for c in cached[2]], cached[3]
        nodes, window, rects = collect(scan)
        _pointer.mark_visible(nodes, window, rects)
        app = next((n.get("app") for n in nodes if n.get("app")), "")
        controls = build_controls(nodes)
        self._cache = (key, now, controls, app) if key is not None else None
        return [replace(c) for c in controls], app

    async def snapshot(self, with_image: bool = True) -> Snapshot:
        def walk():
            from brobuddy_core import macos_symbols
            macos_symbols.warm()
            scan = _pointer._scan_windows(_pointer._brobuddy_pids())
            return self.read(scan, _pointer._collect_frontmost_nodes, time.monotonic())
        controls, app = await asyncio.wait_for(asyncio.to_thread(walk), 5)
        snap = Snapshot(controls=controls, app=app, bundle_id=await asyncio.to_thread(_front_bundle))
        if with_image:
            from brobuddy_core.screen_events import announce_capture
            async with announce_capture("guide_me"):
                result, geometry = await asyncio.wait_for(asyncio.to_thread(_pointer._capture_identified, 1280, 70), 6)
            if result:
                snap.image_base64, snap.mime_type, snap.geometry = result["image_base64"], result["mime_type"], geometry
        return snap

    async def hit_test(self, gx: float, gy: float) -> Optional[Dict[str, Any]]:
        return await _pointer._hit_test(gx, gy, 1.5)

    def pointer_for(self, target: Dict[str, Any], duration: float = 10) -> Optional[Dict[str, Any]]:
        """The existing pointer payload for a target, so the overlay can render it unchanged."""
        point = target.get("point") or {}
        try:
            display = _pointer._display_for_point(point["x"], point["y"])
            if display is None:
                return None
            rect = target["rect"]
            return _pointer.build_element_pointer(rect, display, target.get("label", ""), duration)
        except Exception:
            return None


def _front_bundle() -> str:
    try:
        from AppKit import NSRunningApplication
        pid = _pointer._target_pid(_pointer._brobuddy_pids())
        app = NSRunningApplication.runningApplicationWithProcessIdentifier_(int(pid)) if pid else None
        return str(app.bundleIdentifier() or "") if app is not None else ""
    except Exception:
        return ""

