"""Visual-only pointer tied to the most recent screenshot's actual geometry."""
from __future__ import annotations

import asyncio
import base64
import math
import struct
import time

from brobuddy_core import pause, self_aside
from brobuddy_core.security import sensitive as _sensitive
from brobuddy_core.screen_events import announce_capture

SENSITIVE_REFUSAL = ("That is a password or other private field, so I won't point at it, circle it or highlight it. "
                     "Tell me what you need and I'll help another way.")


class SensitiveFieldError(Exception):
    """The requested element is a password / card / OTP / recovery field: never pointed at."""


def jpeg_size(data: bytes) -> tuple[int, int]:
    """Read encoded dimensions, not the pre-downscale capture dimensions."""
    if data[:2] != b"\xff\xd8":
        raise ValueError("Expected JPEG screenshot")
    offset = 2
    while offset < len(data):
        if data[offset] != 255:
            raise ValueError("Invalid JPEG marker")
        while data[offset] == 255:
            offset += 1
        marker = data[offset]
        offset += 1
        length = struct.unpack_from(">H", data, offset)[0]
        if marker in (0xC0, 0xC1, 0xC2):
            height, width = struct.unpack_from(">HH", data, offset + 3)
            return width, height
        offset += length
    raise ValueError("Screenshot dimensions unavailable")


def validate_pointer(x, y, label, duration, geometry):
    if not geometry or time.monotonic() - geometry["captured_at"] > 120:
        raise ValueError("Take a fresh screenshot before pointing")
    for value in (x, y, duration):
        if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value):
            raise ValueError("Pointer coordinates and duration must be finite numbers")
    if not 0 <= x < geometry["image_width"] or not 0 <= y < geometry["image_height"]:
        raise ValueError("Pointer is outside the screenshot")
    if not 0.2 <= duration <= 10:
        raise ValueError("Pointer duration must be between 0.2 and 10 seconds")
    if not isinstance(label, str) or len(label) > 160 or any(ord(c) < 32 for c in label):
        raise ValueError("Pointer label must be plain text of at most 160 characters")
    return {k: v for k, v in geometry.items() if k != "captured_at"} | {
        "x": x, "y": y, "label": label, "duration": duration,
    }


# --- Accessibility locator -------------------------------------------------

ACTIONABLE_ROLES = frozenset({
    "AXButton", "AXMenuItem", "AXMenuBarItem", "AXCheckBox", "AXRadioButton", "AXPopUpButton",
    "AXMenuButton", "AXLink", "AXTab", "AXDisclosureTriangle", "AXToolbarButton",
    "AXSegmentedControl", "AXComboBox", "AXSlider", "AXTextField",
})
_VALUE_ROLES = frozenset({"AXStaticText", "AXButton"})
# Text labels are never the target: a match credits the control they belong to.
_TEXT_ROLES = frozenset({"AXStaticText", "AXHeading"})
# Containers would put the cursor in the middle of a window or pane.
_CONTAINER_ROLES = frozenset({"AXApplication", "AXWindow", "AXWebArea", "AXScrollArea", "AXSplitGroup",
                              "AXLayoutArea", "AXSheet", "AXDrawer", "AXBrowser", "AXOutline", "AXTable", "AXList",
                              "AXGroup", "AXToolbar", "AXRow", "AXCell", "AXMenu", "AXTabGroup", "AXMenuBar"})
MAX_TARGET_SIDE = 600  # points; anything bigger is a pane, not a control
_BROBUDDY_NAMES = frozenset({"BroBuddy", "BroBuddyApp", "BROBUDDY"})
# The click target is still under a BroBuddy window after asking it to step aside (old app, no app).
NOT_CLEAR = ("BroBuddy's own window could not move out of the way, so no click was made "
             "(BroBuddy never clicks itself). Try again, or use click_element.")
_BROBUDDY_BUNDLE = "com.jarvis.autonomous.mac"
_SECURE_ROLES = _sensitive.SECURE_ROLES  # checked against role AND subrole (password fields are AXTextField/AXSecureTextField)
# Not role_description: "button" would match every button.
_MATCH_FIELDS = ("title", "description", "help", "identifier")
AX_NODE_CAP = 3000
AX_TIME_BUDGET = 2.2  # seconds across all walked windows; tools wait 4 s in total
AX_VISIT_CAP = 8000  # elements read per walk (containers are read but not kept)
AX_DEPTH_CAP = 48
AX_SOFT_SHARE = 0.6  # share of AX_NODE_CAP plain text/images may use; the rest is kept for controls
# One batched round trip per element; AXValue is read separately, only when a label needs it (never secure).
_WALK_ATTRS = ("AXRole", "AXSubrole", "AXPosition", "AXSize", "AXTitle", "AXDescription", "AXHelp",
               "AXIdentifier", "AXChildren")
# A labelled control's children are its label, icon or closed menu: not walked.
_LEAF_WHEN_LABELLED = frozenset({"AXButton", "AXLink", "AXMenuItem", "AXCheckBox", "AXRadioButton", "AXTab",
                                 "AXToolbarButton", "AXPopUpButton", "AXMenuButton", "AXDisclosureTriangle",
                                 "AXTextField"})


def _text_score(query: str, text) -> int:
    """3 exact, 2 word-prefix, 1 substring, 0 none. query is already lowercased."""
    if not isinstance(text, str) or not text:
        return 0
    text = text.strip().lower()
    if text == query:
        return 3
    if text.startswith(query) or any(w.startswith(query) for w in text.replace("-", " ").split()):
        return 2
    return 1 if query in text else 0


def _node_sensitive(node) -> bool:
    """The one shared check (security/sensitive.py) applied to a walked AX node dict."""
    return _sensitive.is_sensitive_element(
        node.get("role"), node.get("subrole"), node.get("title"), node.get("description"), node.get("help"),
        node.get("identifier"), value_present=bool(node.get("value")), role_description=node.get("role_description"),
        protected=bool(node.get("sensitive")))


def sensitive_match(query: str, nodes) -> bool:
    """True when the query names a visible secure/sensitive field (so the caller can refuse kindly)."""
    terms = [t.strip().lower() for t in (query or "").split("|") if t.strip()]
    for node in nodes:
        if node.get("rejected") or (node.get("role") or "") in _CONTAINER_ROLES or not _node_sensitive(node):
            continue
        if any(_text_score(t, node.get(f)) for t in terms for f in _MATCH_FIELDS):
            return True
    return False


def rank_elements(query: str, nodes):
    """Pure matcher. query may list alternatives: "Refresh|Reload". nodes: dicts with role,
    title, description, help, identifier, role_description, value, x, y, width, height
    (global points) and optional "control" (nearest actionable ancestor node). Returns the
    control to point at, or None. Secure fields never match; text labels credit their control."""
    terms = [t.strip().lower() for t in (query or "").split("|") if t.strip()]
    if not terms:
        return None
    best, best_score = None, 0
    for node in nodes:
        role = node.get("role") or ""
        if role in _CONTAINER_ROLES or _node_sensitive(node):
            continue
        fields = [node.get(f) for f in _MATCH_FIELDS]
        if role in _VALUE_ROLES:
            fields.append(node.get("value"))
        match = max(_text_score(t, f) for t in terms for f in fields)
        if not match:
            continue
        target = node
        if role in _TEXT_ROLES:
            target = node.get("control")  # point at the button, not the word
            if target is None or _node_sensitive(target):
                continue
        width, height = target.get("width") or 0, target.get("height") or 0
        if target.get("rejected") or not 0 < width <= MAX_TARGET_SIDE or not 0 < height <= MAX_TARGET_SIDE:
            continue
        score = match * 10 + (5 if (target.get("role") or "") in ACTIONABLE_ROLES else 0)
        if score > best_score:  # strict: earlier (shallower, breadth-first) wins ties
            best, best_score = target, score
    return best


def build_element_pointer(node, display, label, duration):
    """display = (display_id, origin_x, origin_y, width, height) in points."""
    display_id, ox, oy, width, height = display
    cx = node["x"] + node["width"] / 2 - ox
    cy = node["y"] + node["height"] / 2 - oy
    geometry = dict(display_id=int(display_id), image_width=width, image_height=height,
                    origin_x=ox, origin_y=oy, screen_width=width, screen_height=height,
                    captured_at=time.monotonic())
    return validate_pointer(cx, cy, label, duration, geometry)


def _ax_value(element, attribute):
    from ApplicationServices import AXUIElementCopyAttributeValue
    err, value = AXUIElementCopyAttributeValue(element, attribute, None)
    return value if err == 0 else None


def _ax_xy(value, size):
    """An AXPosition/AXSize AXValue as an (x, y) / (width, height) tuple, else None."""
    if value is None or isinstance(value, tuple):
        return value
    from ApplicationServices import AXValueGetValue, kAXValueCGPointType, kAXValueCGSizeType
    ok, decoded = AXValueGetValue(value, kAXValueCGSizeType if size else kAXValueCGPointType, None)
    if not ok:
        return None
    return (decoded.width, decoded.height) if size else (decoded.x, decoded.y)


def _ax_attrs(element, names):
    """{attribute: value} in ONE round trip (AXUIElementCopyMultipleAttributeValues), falling back to a
    read per attribute. Missing or failed attributes are None; AXPosition/AXSize come back as tuples."""
    out = None
    try:
        from ApplicationServices import (AXUIElementCopyMultipleAttributeValues, AXValueGetType, AXValueGetTypeID,
                                         kAXValueAXErrorType)
        from CoreFoundation import CFGetTypeID
        err, values = AXUIElementCopyMultipleAttributeValues(element, list(names), 0, None)
        if err != 0 or values is None or len(values) != len(names):
            return dict.fromkeys(names)  # dead/busy element: no second try per attribute
        out = {}
        for name, value in zip(names, values):  # a failed attribute is an AXValue of the error type
            is_error = (value is not None and not isinstance(value, (str, int, float, list, tuple))
                        and CFGetTypeID(value) == AXValueGetTypeID() and AXValueGetType(value) == kAXValueAXErrorType)
            out[name] = None if is_error else value
    except Exception:
        out = None  # no batch API (or not a real element): one read per attribute
    if out is None:
        out = {name: _ax_value(element, name) for name in names}
    for name in ("AXPosition", "AXSize"):
        if name in out:
            try:
                out[name] = _ax_xy(out[name], name == "AXSize")
            except Exception:
                out[name] = None
    return out


def _ax_point_size(element):
    from ApplicationServices import AXValueGetValue, kAXValueCGPointType, kAXValueCGSizeType
    pos, size = _ax_value(element, "AXPosition"), _ax_value(element, "AXSize")
    if pos is None or size is None:
        return None
    ok1, point = AXValueGetValue(pos, kAXValueCGPointType, None)
    ok2, dims = AXValueGetValue(size, kAXValueCGSizeType, None)
    return (point.x, point.y, dims.width, dims.height) if ok1 and ok2 else None


def _brobuddy_pids():
    """BroBuddy's own processes (this server and the Mac app): never the thing being taught."""
    import os
    from AppKit import NSWorkspace
    pids = {os.getpid()}
    for app in NSWorkspace.sharedWorkspace().runningApplications():
        if app.bundleIdentifier() == _BROBUDDY_BUNDLE or app.localizedName() in _BROBUDDY_NAMES:
            pids.add(int(app.processIdentifier()))
    return pids


def _scan_windows(skip):
    """(pid, bounds, brobuddy_rects): the frontmost normal window that is not BroBuddy, preferring the
    monitor under the mouse, plus the BroBuddy window rects stacked IN FRONT of it (a target under
    one is not visible; a BroBuddy window behind the target app hides nothing)."""
    import Quartz
    windows = Quartz.CGWindowListCopyWindowInfo(
        Quartz.kCGWindowListOptionOnScreenOnly | Quartz.kCGWindowListExcludeDesktopElements, Quartz.kCGNullWindowID) or []
    brobuddy_rects, candidates = [], []
    for order, info in enumerate(windows):  # front to back
        pid = int(info.get("kCGWindowOwnerPID", 0))
        if pid in skip or info.get("kCGWindowOwnerName") in _BROBUDDY_NAMES:
            # The pointer overlay is a full-screen, click-through panel at screen-saver level;
            # counting it would mark every point as "inside BroBuddy".
            if info.get("kCGWindowLayer", 0) < 1000:
                brobuddy_rects.append((order, _window_rect(info)))
        elif (info.get("kCGWindowLayer", 1) == 0 and info.get("kCGWindowAlpha", 1) > 0
              and info.get("kCGWindowOwnerName") not in {"Window Server", "Dock"}):
            bounds = _window_rect(info)
            if bounds[2] >= 100 and bounds[3] >= 50:  # skip 1x1 helper windows
                candidates.append((order, pid, bounds))
    if not candidates:
        return None, None, [r for _, r in brobuddy_rects]
    display = _display_bounds(_display_under_mouse())
    on_display = [c for c in candidates if display and _intersects(c[2], display)]
    order, pid, bounds = (on_display or candidates)[0]
    return pid, bounds, [r for o, r in brobuddy_rects if o < order]


def _window_rect(info):
    return tuple(float(info.get("kCGWindowBounds", {}).get(k, 0)) for k in ("X", "Y", "Width", "Height"))


def _brobuddy_on_top_at(x, y, skip):
    """True when the topmost visible window at global point (x, y) belongs to BroBuddy, i.e. a
    real click there would land in BroBuddy. The click-through pointer overlay is ignored."""
    import Quartz
    windows = Quartz.CGWindowListCopyWindowInfo(
        Quartz.kCGWindowListOptionOnScreenOnly | Quartz.kCGWindowListExcludeDesktopElements, Quartz.kCGNullWindowID) or []
    for info in windows:  # front to back
        if info.get("kCGWindowLayer", 0) >= 1000 or info.get("kCGWindowAlpha", 1) <= 0:
            continue
        if _contains(_window_rect(info), x, y):
            return int(info.get("kCGWindowOwnerPID", 0)) in skip or info.get("kCGWindowOwnerName") in _BROBUDDY_NAMES
    return False


def _target_pid(skip):
    return _scan_windows(skip)[0]


def _intersects(a, b):
    return a[0] < b[0] + b[2] and b[0] < a[0] + a[2] and a[1] < b[1] + b[3] and b[1] < a[1] + a[3]


def _contains(rect, x, y):
    return rect[0] <= x < rect[0] + rect[2] and rect[1] <= y < rect[1] + rect[3]


def _display_bounds(display_id):
    if display_id is None:
        return None
    try:
        import Quartz
        b = Quartz.CGDisplayBounds(display_id)
        return (b.origin.x, b.origin.y, b.size.width, b.size.height)
    except Exception:
        return None


def _collect_frontmost_nodes(scan=None):
    """Walk the AX tree of the window the user is looking at (never BroBuddy): its focused window
    plus the top-level menu bar titles (closed menus are not descended into: they would report
    phantom frames). Bounded by node count and time. ``scan`` is a _scan_windows result already
    taken. Returns (nodes, window_bounds, brobuddy_rects)."""
    from ApplicationServices import AXIsProcessTrusted, AXUIElementSetAttributeValue
    if not AXIsProcessTrusted():
        raise PermissionError("Accessibility permission is not granted to BroBuddy")
    pid, bounds, brobuddy_rects = scan or _scan_windows(_brobuddy_pids())
    if pid is None:
        raise RuntimeError("No app window is open besides BroBuddy")
    from ApplicationServices import AXUIElementCreateApplication, AXUIElementSetMessagingTimeout
    root = AXUIElementCreateApplication(pid)
    # A busy app can stall each AX call ~6 s by default; this timeout covers its child elements too.
    AXUIElementSetMessagingTimeout(root, 0.25)
    # Chromium/Electron only expose web-page controls once asked, and build that tree lazily.
    newly_enabled = _ax_value(root, "AXManualAccessibility") is not True
    AXUIElementSetAttributeValue(root, "AXManualAccessibility", True)
    window = _ax_value(root, "AXFocusedWindow") or _ax_value(root, "AXMainWindow")
    deadline = time.monotonic() + AX_TIME_BUDGET
    front_deadline = time.monotonic() + AX_TIME_BUDGET * 0.6  # the focused window gets most of it
    nodes = _walk(root, window, front_deadline)
    if newly_enabled and len(nodes) < 30:
        time.sleep(0.3)
        nodes = _walk(root, window, front_deadline)
    # Bounds of the window actually walked: the frontmost system window can be a toolbar strip
    # (seen with Zen: 1440x68), which would wrongly hide everything in the real window.
    frame = _ax_point_size(window) if window is not None else None
    app_name = _app_name(pid)
    for node in nodes:
        node["frame"] = frame
        node["app"] = app_name
    # The item may be in another window of the same app (two Finder windows, the focused one
    # covered). AXWindows is front to back; a spot covered by a window in front is not visible.
    in_front = [frame] if frame else []
    for other in list(_ax_value(root, "AXWindows") or [])[:4]:
        if len(in_front) >= 3 or time.monotonic() >= deadline:
            break
        other_frame = _ax_point_size(other)
        if not other_frame or other_frame == frame or _ax_value(other, "AXMinimized") is True:
            continue
        for node in _walk(root, other, deadline, menu_bar=False):
            cx, cy = node["x"] + node["width"] / 2, node["y"] + node["height"] / 2
            node["frame"] = other_frame
            node["app"] = app_name
            node["occluded"] = any(_contains(f, cx, cy) for f in in_front)
            nodes.append(node)
        in_front.append(other_frame)
    return nodes, (frame or bounds), brobuddy_rects


def _walk(root, window, deadline=None, menu_bar=True):
    """Breadth-first AX walk, one batched read per element. Subtrees scrolled out of view or off the
    window are skipped, labelled controls are not descended into, containers are read but not kept,
    and plain text/images only get a share of the node cap. Partial at the deadline."""
    bar = _ax_value(root, "AXMenuBar") if menu_bar else None
    menu_items = list(_ax_value(bar, "AXChildren") or []) if bar is not None else []
    # (element, control, descend, path, clip rect, depth)
    queue = [(window, None, True, "AXWindow", None, 0)] if window is not None else []
    # titles only, no closed-menu descent
    queue += [(item, None, False, f"AXMenuBar/{i}", None, 0) for i, item in enumerate(menu_items)]
    nodes, index, plain = [], 0, 0
    soft = int(AX_NODE_CAP * AX_SOFT_SHARE)
    deadline = deadline or time.monotonic() + AX_TIME_BUDGET
    while index < len(queue) and index < AX_VISIT_CAP and len(nodes) < AX_NODE_CAP and time.monotonic() < deadline:
        element, control, descend, path, clip, depth = queue[index]
        index += 1
        attrs = _ax_attrs(element, _WALK_ATTRS)
        role, subrole = str(attrs["AXRole"] or ""), str(attrs["AXSubrole"] or "")
        secure = _sensitive.is_secure_role(role, subrole)  # password fields: labels only, never the value
        pos, size = attrs["AXPosition"], attrs["AXSize"]
        geometry = (*pos, *size) if pos and size else None
        if time.monotonic() >= deadline:
            break
        node, labelled = None, False
        if geometry and geometry[2] > 0 and geometry[3] > 0:
            if path == "AXWindow":
                clip = geometry
            elif clip is not None and not _intersects(geometry, clip):
                continue  # scrolled away or outside the window: the whole subtree is hidden
            if role in _SCROLL_CLIP_ROLES and clip is not None:
                clip = _clip(clip, geometry)
            node = {"role": role, "subrole": subrole, "x": geometry[0], "y": geometry[1],
                    "width": geometry[2], "height": geometry[3], "control": control,
                    "path": path[:400]}  # child-index path, for re-finding a saved control
            for key, attribute in (("title", "AXTitle"), ("description", "AXDescription"),
                                   ("help", "AXHelp"), ("identifier", "AXIdentifier")):
                value = attrs[attribute]
                node[key] = str(value) if isinstance(value, str) else None
            labelled = bool((node["title"] or "").strip() or (node["description"] or "").strip())
            if secure:
                node["sensitive"] = True  # the shared check refuses to match or point at it
            elif (role == "AXButton" and not labelled) or (role == "AXStaticText" and control is not None):
                value = _ax_value(element, "AXValue")  # a label for an unlabelled control only
                node["value"] = value if isinstance(value, str) and len(value) <= 200 else None
            interactive = role in ACTIONABLE_ROLES or role == "AXRow" or (role in _TEXT_ROLES and control is not None)
            if interactive:
                nodes.append(node)
            elif role not in _CONTAINER_ROLES and plain < soft:
                plain += 1
                nodes.append(node)
        if not descend or secure or depth >= AX_DEPTH_CAP or (labelled and role in _LEAF_WHEN_LABELLED):
            continue
        children = attrs["AXChildren"]
        if children:
            # Sidebar/list items (Finder, Mail, Settings) are AXRow > AXCell > AXStaticText with no
            # button: the row is the clickable item, so it stands in when no real control is above.
            is_item = role in ACTIONABLE_ROLES or (role == "AXRow" and control is None)
            child_control = node if node is not None and is_item else control
            queue.extend((child, child_control, True, f"{path}/{i}", clip, depth + 1) for i, child in enumerate(children))
    return nodes


_SCROLL_CLIP_ROLES = frozenset({"AXScrollArea"})


def _clip(a, b):
    x, y = max(a[0], b[0]), max(a[1], b[1])
    return (x, y, max(0.0, min(a[0] + a[2], b[0] + b[2]) - x), max(0.0, min(a[1] + a[3], b[1] + b[3]) - y))


def _display_for_point(x, y):
    import Quartz
    err, ids, count = Quartz.CGGetDisplaysWithPoint((x, y), 1, None, None)
    if err != 0 or not count:
        return None
    bounds = Quartz.CGDisplayBounds(ids[0])
    return int(ids[0]), bounds.origin.x, bounds.origin.y, bounds.size.width, bounds.size.height


def _app_name(pid) -> str:
    try:
        from AppKit import NSRunningApplication
        app = NSRunningApplication.runningApplicationWithProcessIdentifier_(int(pid))
        return _clean(app.localizedName() if app is not None else "", 60)
    except Exception:
        return ""


def _clean(text, limit=60):
    """Page/app-supplied text goes back to the model: strip control chars and cap it."""
    return "".join(c for c in str(text or "") if ord(c) >= 32)[:limit]


def mark_visible(nodes, window, brobuddy_rects):
    """Set node["rejected"] for hidden nodes; returns {id(node): display} for the visible ones."""
    displays = {}
    for node in nodes:  # visible = on a display, inside the target window, not under BroBuddy
        cx, cy = node["x"] + node["width"] / 2, node["y"] + node["height"] / 2
        display = _display_for_point(cx, cy)
        own = node.get("frame") or window  # the window this node was walked from
        hidden = (display is None or node.get("occluded") or any(_contains(r, cx, cy) for r in brobuddy_rects)
                  or (own is not None and node.get("role") != "AXMenuBarItem" and not _contains(own, cx, cy))
                  or (own is not None and node["width"] * node["height"] > 0.25 * own[2] * own[3]))
        node["rejected"] = hidden
        if not hidden:
            displays[id(node)] = display
    return displays


def _locate_element(query, label, duration):
    nodes, window, brobuddy_rects = _collect_frontmost_nodes()
    displays = mark_visible(nodes, window, brobuddy_rects)
    node = rank_elements(query, nodes)
    if node is None:
        if sensitive_match(query, nodes):
            raise SensitiveFieldError(query)
        return None
    pointer = build_element_pointer(node, displays[id(node)], label, duration)
    return {"status": "pointed", "pointer": pointer,
            "element": {"role": node["role"], "title": _clean(node.get("title") or node.get("description"))},
            # Not shown to the model: what the click policy rates and the approval card names.
            "labels": _sensitive.element_labels(node), "app": node.get("app") or ""}


def _element_at_point(x, y):
    """Accessibility element under a global screen point, as the control a click would hit.

    Walks up from the hit element to the first actionable control (never into a container such as
    a window or web area, whose title says nothing about the click). Returns None when nothing is
    there; otherwise {"role", "labels", "sensitive", "app", "resolved"}. Never reads the value of a
    text field. May block on a busy app: callers bound it with a timeout and treat failure as
    "unresolved".
    """
    from ApplicationServices import (AXIsProcessTrusted, AXUIElementCopyElementAtPosition, AXUIElementCreateSystemWide,
                                     AXUIElementGetPid, AXUIElementSetMessagingTimeout)
    if not AXIsProcessTrusted():
        raise PermissionError("Accessibility permission is not granted to BroBuddy")
    system = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(system, 0.25)
    err, element = AXUIElementCopyElementAtPosition(system, float(x), float(y), None)
    if err != 0 or element is None:
        return None
    AXUIElementSetMessagingTimeout(element, 0.25)
    deadline = time.monotonic() + 1.5
    labels, sensitive, role, node = [], False, "", element
    for _ in range(8):
        if node is None or time.monotonic() >= deadline:
            break
        node_role = str(_ax_value(node, "AXRole") or "")
        if node_role in _CONTAINER_ROLES:
            break
        subrole = str(_ax_value(node, "AXSubrole") or "")
        fields = {}
        for key, attribute in (("title", "AXTitle"), ("description", "AXDescription"), ("help", "AXHelp"),
                               ("identifier", "AXIdentifier")):
            value = _ax_value(node, attribute)
            fields[key] = str(value) if isinstance(value, str) else None
        value = None
        if node_role in _VALUE_ROLES and not _sensitive.is_secure_role(node_role, subrole):
            value = _ax_value(node, "AXValue")
            value = value if isinstance(value, str) and len(value) <= 200 else None
        if _sensitive.is_sensitive_element(node_role, subrole, fields["title"], fields["description"], fields["help"],
                                           fields["identifier"], value_present=bool(value),
                                           protected=bool(_ax_value(node, "AXProtectedContent"))):
            sensitive = True
        labels += [_clean(v, 160) for v in (fields["title"], fields["description"], value, fields["help"]) if v and v.strip()]
        role = role or node_role
        if node_role in ACTIONABLE_ROLES:
            role = node_role
            break
        node = _ax_value(node, "AXParent")
    err, pid = AXUIElementGetPid(element, None)
    labels = list(dict.fromkeys(labels))
    return {"role": role, "labels": labels, "sensitive": sensitive, "app": _app_name(pid) if err == 0 else "",
            "resolved": bool(labels) or sensitive}


async def _hit_test(gx, gy, timeout=2.5):
    """_element_at_point off the event loop, time-bounded; None on any failure (unresolved)."""
    try:
        return await asyncio.wait_for(asyncio.to_thread(_element_at_point, gx, gy), timeout)
    except Exception:
        return None


def _focused_field_probe():
    """Is the keyboard-focused field a password / card / OTP / recovery field? Never reads its value."""
    from ApplicationServices import AXIsProcessTrusted, AXUIElementCreateSystemWide, AXUIElementSetMessagingTimeout
    if not AXIsProcessTrusted():
        return {"sensitive": False}
    system = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(system, 0.25)
    element = _ax_value(system, "AXFocusedUIElement")
    if element is None:
        return {"sensitive": False}
    AXUIElementSetMessagingTimeout(element, 0.25)
    role, subrole = str(_ax_value(element, "AXRole") or ""), str(_ax_value(element, "AXSubrole") or "")
    texts = [_ax_value(element, a) for a in ("AXTitle", "AXDescription", "AXHelp", "AXIdentifier", "AXPlaceholderValue")]
    texts = [t if isinstance(t, str) else None for t in texts]
    role_description = str(_ax_value(element, "AXRoleDescription") or "")
    return {"sensitive": _sensitive.is_sensitive_element(
        role, subrole, texts[0], texts[1], texts[2], texts[3], placeholder=texts[4],
        role_description=role_description,
        protected=bool(_ax_value(element, "AXProtectedContent"))), "role": role,
        # Labels only (never the value): lets the policy tell a search field from a compose box.
        "subrole": subrole, "title": texts[0] or "", "description": texts[1] or "", "help": texts[2] or "",
        "identifier": texts[3] or "", "placeholder": texts[4] or "", "role_description": role_description}


def _display_under_mouse():
    """The monitor holding the user's real cursor, where their attention is."""
    try:
        import Quartz
        location = Quartz.CGEventGetLocation(Quartz.CGEventCreate(None))
        found = _display_for_point(location.x, location.y)
        return found[0] if found else None
    except Exception:
        return None


def _image_without_brobuddy(bounds):
    """Display image without BroBuddy's own windows (HUD, island, orb, pointer), so the model
    never points at BroBuddy's text. None when nothing of BroBuddy is on screen or the API fails."""
    try:
        import Quartz
        skip = _brobuddy_pids()
        infos = Quartz.CGWindowListCopyWindowInfo(Quartz.kCGWindowListOptionOnScreenOnly, Quartz.kCGNullWindowID) or []
        keep = [int(i["kCGWindowNumber"]) for i in infos if int(i.get("kCGWindowOwnerPID", 0)) not in skip]
        if not keep or len(keep) == len(infos):
            return None
        return Quartz.CGWindowListCreateImageFromArray(bounds, keep, Quartz.kCGWindowImageDefault)
    except Exception:
        return None  # shortcut: falls back to a plain display capture (BroBuddy visible) if this API is unavailable


def _capture_identified(max_dimension, quality):
    try:
        import Quartz
        from brobuddy_core.screen import Image, ScreenFrame, ScreenVisionPipeline
        if Image is None or not Quartz.CGPreflightScreenCaptureAccess():
            return None, None
        display = _display_under_mouse() or Quartz.CGMainDisplayID()
        bounds = Quartz.CGDisplayBounds(display)
        image = _image_without_brobuddy(bounds) or Quartz.CGDisplayCreateImage(display)
        if image is None:
            return None, None
        width, height = Quartz.CGImageGetWidth(image), Quartz.CGImageGetHeight(image)
        data = Quartz.CGDataProviderCopyData(Quartz.CGImageGetDataProvider(image))
        pil = Image.frombuffer("RGBA", (width, height), data, "raw", "BGRA",
                               Quartz.CGImageGetBytesPerRow(image), 1).convert("RGB")
        pipeline = ScreenVisionPipeline()
        try:
            encoded, mime = pipeline.encode_for_vision(ScreenFrame(pil, width, height, time.time()),
                                                       max_dimension=max_dimension, quality=quality)
        finally:
            if pipeline._sct is not None:
                pipeline._sct.close()
        image_width, image_height = jpeg_size(base64.b64decode(encoded))
        geometry = dict(display_id=int(display), image_width=image_width, image_height=image_height,
                        origin_x=bounds.origin.x, origin_y=bounds.origin.y,
                        screen_width=bounds.size.width, screen_height=bounds.size.height,
                        captured_at=time.monotonic())
        return dict(status="captured", mime_type=mime, image_base64=encoded, width=width, height=height,
                    pointer_geometry={k: v for k, v in geometry.items() if k != "captured_at"}), geometry
    except (ImportError, AttributeError, ValueError, RuntimeError, struct.error, IndexError):
        return None, None


# shortcut: one agent per process, so one module-level publisher; set by BroBuddyAgent.__init__.
# None means clicks still happen, just without the glide animation.
_publish_pointer = None
GLIDE_WAIT = 0.85  # seconds the overlay needs to glide to the target before the real click
MOUSE_MOVED_LIMIT = 20.0  # points the user may nudge the real mouse during the glide


def set_pointer_publisher(fn):
    """fn: async callable taking a pointer payload dict, or None to disable the animation."""
    global _publish_pointer
    _publish_pointer = fn


def _mouse_location():
    try:
        import Quartz
        location = Quartz.CGEventGetLocation(Quartz.CGEventCreate(None))
        return location.x, location.y
    except Exception:
        return None


SNAP_RADIUS = 250  # points: how far a screenshot guess may be from the real element and still snap


def _global_point(payload):
    """Global screen point (CGEvent space) of a pointer payload given in image pixels."""
    return (payload["origin_x"] + payload["x"] / payload["image_width"] * payload["screen_width"],
            payload["origin_y"] + payload["y"] / payload["image_height"] * payload["screen_height"])


async def _snap_to_label(payload, label, duration):
    """Screenshot coordinates from the model are often tens of points off. When the label names a
    visible accessibility element near the guess, use the element's real position instead.
    Returns _locate_element's result, or None to keep the guess."""
    label = (label or "").strip()
    if not label:
        return None
    try:
        found = await asyncio.wait_for(asyncio.to_thread(_locate_element, label, _clean(label, 160), duration), 4)
    except Exception:  # snapping is a refinement; any AX failure keeps the guess
        return None
    if not found:
        return None
    gx, gy = _global_point(payload)
    fx, fy = _global_point(found["pointer"])
    return found if math.hypot(fx - gx, fy - gy) <= SNAP_RADIUS else None


# --- Stop everything ---------------------------------------------------------
# Bumped by abort_pending_clicks(): a glide that started before the bump never performs its click.
_stop_epoch = 0
_clicks_in_flight = 0
STOPPED_RESULT = {"status": "cancelled", "error": "Click cancelled: stopped by you."}


def abort_pending_clicks() -> int:
    """Panic stop. Every glide-then-click that has not yet clicked will not click. Returns how many
    were in flight (so the caller can report ``click_aborted``). Idempotent and instant."""
    global _stop_epoch
    _stop_epoch += 1
    return _clicks_in_flight


def _refused(label, level):
    what = f"\u201c{label}\u201d" if label else "that control"
    return {"status": "error", "error": f"Refused: {what} needs a stronger approval than the one given "
            f"(level {level}). Ask again so the user can review exactly what will be clicked."}


async def _click_at(gx, gy, button, double):
    from brobuddy_core.tools import input as input_tools
    return await input_tools.mouse_click(int(round(gx)), int(round(gy)), button=button, double=double)


async def _glide_then_click(pointer, gx, gy, button, double, info, gate_level=None, said=()):
    """Publish the pointer, wait for the glide, then click unless the user grabbed the mouse or hit
    stop. ``gate_level`` (set only for gatekeeper-approved calls) is the worst control class the
    approval covered: the control under the point is looked up again right before the click and the
    click is refused if it got worse (UI moved, popup appeared)."""
    global _clicks_in_flight
    epoch = _stop_epoch
    _clicks_in_flight += 1
    try:
        return await _glide_then_click_inner(pointer, gx, gy, button, double, info, gate_level, said, epoch)
    finally:
        _clicks_in_flight -= 1
        await self_aside.restore()  # BroBuddy's windows come back after the click


async def _glide_then_click_inner(pointer, gx, gy, button, double, info, gate_level, said, epoch):
    start = _mouse_location()
    started = time.monotonic()
    payload = dict(pointer, click=True)
    if _publish_pointer is not None:
        try:
            await _publish_pointer(payload)
        except Exception:
            pass  # animation is cosmetic; never block the click on it
    await asyncio.sleep(GLIDE_WAIT)
    if _stop_epoch != epoch:
        return dict(STOPPED_RESULT)
    if pause.activity_since(started, ("mouse",)):  # the Mac app saw real user mouse input during the glide
        return {"status": "cancelled", "error": "Click cancelled because you moved the mouse."}
    now = _mouse_location()
    if start and now and math.hypot(now[0] - start[0], now[1] - start[1]) > MOUSE_MOVED_LIMIT:
        return {"status": "cancelled", "error": "Click cancelled because you moved the mouse."}
    # A BroBuddy window (main window, approval card, island) may cover the target: it steps aside.
    try:
        clear = await self_aside.clear_point(gx, gy)
    except Exception:
        return {"status": "error", "error": "Cannot verify the target is outside BroBuddy, so no click was made."}
    if not clear:
        return {"status": "error", "error": NOT_CLEAR}
    if gate_level is not None:
        hit = await _hit_test(gx, gy, 1.5)
        if hit:
            level, kind, _word = _sensitive.classify_click(hit["labels"], said, role=hit.get("role"), sensitive=hit["sensitive"])
            if level > int(gate_level):
                return _refused(hit["labels"][0] if hit["labels"] else "", level)
    if _stop_epoch != epoch:  # last look before the real click: stop during the glide or the lookup wins
        return dict(STOPPED_RESULT)
    result = await _click_at(gx, gy, button, double)
    if isinstance(result, dict) and result.get("status") not in (None, "success"):
        return {"status": "error", "error": str(result.get("error") or "Click failed")}
    return {"status": "clicked", **info, "x": int(round(gx)), "y": int(round(gy)), "button": button, "double": double}


def register_pointer_tools(registry):
    screenshot = registry.get_tool("take_screenshot")
    original = screenshot.handler
    geometry = None

    async def capture(max_dimension: int = 1280, quality: int = 70):
        nonlocal geometry
        geometry = None
        registry.screenshot_geometry = None
        # Capture the identified display itself: an MSS monitor index is not a
        # stable display identity. Unsupported capture backends remain usable,
        # but cannot point rather than guessing which display they captured.
        async with announce_capture("take_screenshot"):  # "looking at your screen" indicator; "end" even on error
            result, source = await asyncio.to_thread(_capture_identified, max_dimension, quality)
        if source is None:
            return await original(max_dimension=max_dimension, quality=quality)  # announces its own capture
        geometry = source
        registry.screenshot_geometry = source  # draw_on_screen(space='screenshot') maps through this
        return result

    screenshot.handler = capture

    async def point_at(x: float, y: float, label: str = "", duration: float = 3):
        payload = validate_pointer(x, y, label, duration, geometry)
        snapped = await _snap_to_label(payload, label, duration)
        final = snapped["pointer"] if snapped else payload
        hit = await _hit_test(*_global_point(final), timeout=1.5)  # never point into a private field
        if hit and hit["sensitive"]:
            return {"status": "error", "error": SENSITIVE_REFUSAL}
        return {"status": "pointed", "pointer": final}

    registry.register("point_at", "Show a visual pointer without clicking. Take a screenshot first; use its encoded image pixel coordinates.", {
        "type": "object", "properties": {"x": {"type": "number"}, "y": {"type": "number"},
        "label": {"type": "string", "maxLength": 160},
        "duration": {"type": "number", "minimum": 0.2, "maximum": 10}}, "required": ["x", "y"],
    })(point_at)

    async def point_at_element(query: str, label: str = "", duration: float = 4):
        query = str(query)
        not_found = {"status": "error", "error": f"No visible element matching '{_clean(query)}' in the app the user is looking at. "
                     "Fall back to take_screenshot then point_at with image pixel coordinates."}
        text = label or str(query)[:160]
        text = "".join(c for c in text if ord(c) >= 32)[:160]
        try:
            found = await asyncio.wait_for(asyncio.to_thread(_locate_element, query, text, duration), 4)
        except SensitiveFieldError:
            return {"status": "error", "error": SENSITIVE_REFUSAL}
        except (asyncio.TimeoutError, ValueError, TypeError):
            return not_found
        except (ImportError, AttributeError):
            return {"status": "error", "error": "Accessibility lookup is unavailable. "
                    "Fall back to take_screenshot then point_at."}
        except PermissionError as exc:
            return {"status": "error", "error": str(exc)}
        except RuntimeError as exc:
            return {"status": "error", "error": f"{exc}. Fall back to take_screenshot then point_at."}
        except Exception:  # any PyObjC/AX surprise degrades to the screenshot fallback
            return not_found
        return found or not_found

    registry.register("point_at_element", "Locate a visible UI element by name in the frontmost app via accessibility and show a visual pointer on it, without clicking. Prefer this for where-is questions; fall back to take_screenshot + point_at if not found.", {
        "type": "object", "properties": {"query": {"type": "string", "maxLength": 160},
        "label": {"type": "string", "maxLength": 160},
        "duration": {"type": "number", "minimum": 0.2, "maximum": 10}}, "required": ["query"],
    })(point_at_element)


    async def click_element(query: str, double: bool = False, button: str = "left", _click_gate=None):
        query = str(query)
        button = str(button).lower()
        if button not in ("left", "right"):
            return {"status": "error", "error": "button must be left or right"}
        not_found = {"status": "error", "error": f"No visible element matching '{_clean(query)}' in the app the user is looking at. "
                     "Fall back to take_screenshot then click_point at the centre of the control."}
        label = _clean((query.split("|")[0]).strip(), 160)
        try:
            found = await asyncio.wait_for(asyncio.to_thread(_locate_element, query, label, 1.5), 4)
        except SensitiveFieldError:
            return {"status": "error", "error": SENSITIVE_REFUSAL.replace("point at it, circle it or highlight it", "click it")}
        except (asyncio.TimeoutError, ValueError, TypeError):
            return not_found
        except (ImportError, AttributeError):
            return {"status": "error", "error": "Accessibility lookup is unavailable. "
                    "Fall back to take_screenshot then click_point."}
        except PermissionError as exc:
            return {"status": "error", "error": str(exc)}
        except RuntimeError as exc:
            return {"status": "error", "error": f"{exc}. Fall back to take_screenshot then click_point."}
        except Exception:
            return not_found
        if not found:
            return not_found
        p = found["pointer"]
        element = found.get("element") or {}
        labels = found.get("labels") or [element.get("title")]
        level, _kind, _word = _sensitive.classify_click(labels, [query], role=element.get("role"))
        if level > int(_click_gate or 0):  # the control is worse than what the approval covered
            return _refused(next((str(t) for t in labels if t), ""), level)
        return await _glide_then_click(p, *_global_point(p), button, bool(double),
                                       {"element": found["element"]}, gate_level=_click_gate, said=[query])

    registry.register("click_element", "Click a visible UI element by name in the frontmost app: the on-screen cursor glides to it, then a real click happens. Use only when the user asks to click, press, open or select something; never for where-is questions (use point_at_element). Not found: take_screenshot then click_point.", {
        "type": "object", "properties": {"query": {"type": "string", "maxLength": 160},
        "double": {"type": "boolean"}, "button": {"type": "string", "enum": ["left", "right"]}},
        "required": ["query"],
    })(click_element)

    async def click_point(x: float, y: float, label: str = "", double: bool = False, button: str = "left",
                          _click_gate=None):
        button = str(button).lower()
        if button not in ("left", "right"):
            return {"status": "error", "error": "button must be left or right"}
        payload = validate_pointer(x, y, label, 1.5, geometry)
        snapped = await _snap_to_label(payload, label, 1.5)
        if snapped:
            payload = snapped["pointer"]
            snapped_level, _k, _w = _sensitive.classify_click(snapped.get("labels") or [], [label],
                                                             role=(snapped.get("element") or {}).get("role"))
            if snapped_level > int(_click_gate or 0):
                return _refused(next((str(t) for t in snapped.get("labels") or [] if t), ""), snapped_level)
        gx, gy = _global_point(payload)
        try:
            clear = await self_aside.clear_point(gx, gy)  # a covering BroBuddy window steps aside
        except Exception:
            return {"status": "error", "error": "Cannot verify the target is outside BroBuddy, so no click was made."}
        if not clear:
            await self_aside.restore()
            return {"status": "error", "error": NOT_CLEAR}
        return await _glide_then_click(payload, gx, gy, button, bool(double), {"element": {"label": _clean(label)}},
                                       gate_level=_click_gate, said=[label])

    registry.register("click_point", "Click at a point given in the LAST take_screenshot image pixels: the on-screen cursor glides there, then a real click happens. Use after click_element fails to find the control; aim at the centre of the control itself. Never clicks inside BroBuddy windows.", {
        "type": "object", "properties": {"x": {"type": "number"}, "y": {"type": "number"},
        "label": {"type": "string", "maxLength": 160}, "double": {"type": "boolean"},
        "button": {"type": "string", "enum": ["left", "right"]}}, "required": ["x", "y"],
    })(click_point)


    # --- what the gatekeeper needs to rate a click by the REAL control under it -------------------

    def _coord(args, *names):
        for name in names:
            value = args.get(name)
            if isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value):
                return float(value)
        return None

    def _merge(parts):
        labels = [t for part in parts if part for t in part.get("labels") or []]
        sensitive = any(part.get("sensitive") for part in parts if part)
        first = next((part for part in parts if part and (part.get("labels") or part.get("sensitive"))), None) or {}
        return {"status": "found" if (labels or sensitive) else "not_found", "resolved": bool(labels or sensitive),
                "labels": labels, "sensitive": sensitive, "role": first.get("role", ""), "app": first.get("app", "")}

    async def resolve_click(tool_name: str, args: dict) -> dict:
        """The control a click would really hit: {"resolved", "labels", "role", "app", "sensitive", "status"}.
        status "error" = lookup failed (caller fails closed); "not_found" = nothing labelled there."""
        if tool_name == "click_element":
            query = str(args.get("query") or "")
            try:
                found = await asyncio.wait_for(asyncio.to_thread(
                    _locate_element, query, _clean(query.split("|")[0].strip(), 160), 1.5), 4)
            except SensitiveFieldError:
                return {"status": "found", "resolved": True, "labels": [], "sensitive": True, "role": "", "app": ""}
            except Exception:
                return {"status": "error", "resolved": False}
            if not found:
                return {"status": "not_found", "resolved": False}
            element = found.get("element") or {}
            labels = [str(t) for t in (found.get("labels") or [element.get("title")]) if t]
            return {"status": "found", "resolved": bool(labels), "labels": labels, "sensitive": False,
                    "role": element.get("role", ""), "app": found.get("app", "")}
        if tool_name == "click_point":
            try:
                payload = validate_pointer(args.get("x"), args.get("y"), str(args.get("label") or ""), 1.5, geometry)
            except Exception:
                return {"status": "error", "resolved": False}
            snapped = await _snap_to_label(payload, str(args.get("label") or ""), 1.5)
            point = _global_point(snapped["pointer"] if snapped else payload)
            hit = await _hit_test(*point)
            parts = [hit]
            if snapped:
                element = snapped.get("element") or {}
                parts.append({"labels": snapped.get("labels") or [element.get("title")], "role": element.get("role", ""),
                              "app": snapped.get("app", "")})
            if hit is None and not snapped:
                return {"status": "error", "resolved": False}
            return _merge(parts)
        # Global-point tools: mouse_click / click (x, y) and drag / mouse_drag (start and end).
        if tool_name in ("drag", "mouse_drag"):
            points = [(_coord(args, "start_x", "from_x", "x"), _coord(args, "start_y", "from_y", "y")),
                      (_coord(args, "end_x", "to_x"), _coord(args, "end_y", "to_y"))]
        else:
            points = [(_coord(args, "x"), _coord(args, "y"))]
        parts = []
        for x, y in points:
            hit = None if x is None or y is None else await _hit_test(x, y)
            if hit is None:
                return {"status": "error", "resolved": False}
            parts.append(hit)
        return _merge(parts)

    async def focus_probe() -> dict:
        return await asyncio.to_thread(_focused_field_probe)

    registry.click_resolver = resolve_click
    registry.focus_probe = focus_probe
