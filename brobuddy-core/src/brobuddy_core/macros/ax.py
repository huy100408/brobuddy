"""Native AX adapter. Never read AXValue or fall back to screen coordinates/global key injection."""
from __future__ import annotations

from collections import deque
from pathlib import Path
import time
from urllib.parse import unquote, urlsplit

from brobuddy_core import macos_permissions
from brobuddy_core.security.frontmost import frontmost_bundle_id, is_own_app, is_terminal_like
from brobuddy_core.security.secrets import redact_text
from brobuddy_core.tools.input import MACOS_KEY_CODES
from brobuddy_core.tools.pointer import _ax_value as attr
from .compiler import TEXT_FIELDS, secure
from .packs import DOCUMENTS, require

KEYS = {k: v for k, v in MACOS_KEY_CODES.items() if k not in
        ("command", "cmd", "option", "alt", "control", "ctrl", "shift", "capslock")}
KEYS.update(dict(zip("asdfhgzxcv", range(10))))
KEYS.update(dict(zip("bqwerty123465", range(11, 24))))
KEYS.update({"9":25, "7":26, "8":28, "0":29, "o":31, "u":32, "i":34, "p":35,
             "l":37, "j":38, "k":40, "n":45, "m":46})


def flags(q):
    return {"command": q.kCGEventFlagMaskCommand, "control": q.kCGEventFlagMaskControl,
            "option": q.kCGEventFlagMaskAlternate, "shift": q.kCGEventFlagMaskShift}


def _label(node, key):
    return redact_text(str(attr(node, key) or ""))[:256]


def _path(element):
    path = []
    while element is not None and len(path) < 48:
        role = attr(element, "AXRole")
        if not role or role == "AXApplication":
            break
        idx = 0
        if role not in ("AXWindow", "AXMenuBar"):
            parent = attr(element, "AXParent")
            if parent is None:
                return []
            children = list(attr(parent, "AXChildren") or [])
            if element not in children:
                return []
            idx = children.index(element)
            element = parent
        path.append({"role": str(role), "index": idx})
        if role in ("AXWindow", "AXMenuBar"):
            break
    return path[::-1]


def describe(node, bundle, window, path):
    loc = {"bundle_id": bundle, "window": window, "role": _label(node, "AXRole"), "path": path,
           "subrole": _label(node, "AXSubrole"), "identifier": _label(node, "AXIdentifier"),
           "role_description": _label(node, "AXRoleDescription"), "placeholder": _label(node, "AXPlaceholderValue")}
    if attr(node, "AXProtectedContent"):
        loc["secure"] = True
    if not secure(loc):
        loc.update(title=_label(node, "AXTitle"), description=_label(node, "AXDescription"))
    if secure(loc):
        loc.update(title="", description="", identifier="", placeholder="", secure=True)
    return loc


class MacAX:
    def __init__(self):
        if macos_permissions.accessibility_trusted() is not True:
            raise PermissionError(macos_permissions.accessibility_error())
        try:
            import ApplicationServices as ax
            import AppKit
            import Quartz
        except ImportError:
            raise RuntimeError("Install brobuddy-core[macos] including pyobjc-framework-ApplicationServices") from None
        self.ax, self.kit, self.q = ax, AppKit, Quartz
        self.system = ax.AXUIElementCreateSystemWide()
        ax.AXUIElementSetMessagingTimeout(self.system, 0.15)

    def _app(self, node):
        err, pid = self.ax.AXUIElementGetPid(node, None)
        if err:
            return None
        return self.kit.NSRunningApplication.runningApplicationWithProcessIdentifier_(pid)

    def record(self, recorder, typ, event):
        q = self.q
        if typ == q.kCGEventKeyDown:
            node = attr(self.system, "AXFocusedUIElement")
        else:
            pt = q.CGEventGetLocation(event)
            err, node = self.ax.AXUIElementCopyElementAtPosition(self.system, pt.x, pt.y, None)
            if err:
                return
        app = self._app(node) if node is not None else None
        bundle = str(app.bundleIdentifier() or "") if app else ""
        if not bundle or is_own_app(bundle):
            return
        window = attr(node, "AXWindow")
        loc = describe(node, bundle, _label(window, "AXTitle") if window else "", _path(node))
        role = loc["role"]
        if not role or not any(loc.get(k) for k in ("path", "title", "description", "identifier")):
            return
        if typ == q.kCGEventKeyDown:
            # Never extract a character or clipboard data from a protected or unknown field.
            if secure(loc):
                if role in TEXT_FIELDS:
                    recorder.feed("type", loc)
                return
            mods = [k for k, mask in flags(q).items() if q.CGEventGetFlags(event) & mask]
            code = q.CGEventGetIntegerValueField(event, q.kCGKeyboardEventKeycode)
            key = next((k for k, v in KEYS.items() if v == code), None)
            if (set(mods) & {"command", "control"} or (key and len(key) > 1 and key != "space")):
                if key:
                    recorder.feed("key_chord", loc, key=key, modifiers=mods)
            elif role in TEXT_FIELDS and not is_terminal_like(bundle):
                _, chars = q.CGEventKeyboardGetUnicodeString(event, 8, None, None)
                recorder.feed("type", loc, text=chars)
        elif typ == q.kCGEventScrollWheel:
            recorder.feed("scroll", loc)
        elif role in ("AXMenuItem", "AXMenuBarItem"):
            recorder.feed("menu_pick", loc)
        else:
            # Finder documents and links can be reproduced without a mouse. Never copy
            # query strings, fragments, userinfo, or signed URLs into a recording.
            if role == "AXLink" or bundle == "com.apple.finder":
                url = str(attr(node, "AXURL") or "")
                parts = urlsplit(url)
                if not parts.query and not parts.fragment and parts.username is None and redact_text(url) == url:
                    if role == "AXLink" and parts.scheme == "https" and url.isascii():
                        recorder.feed("open_url", target=url)
                        return
                    path = unquote(parts.path)
                    if (parts.scheme == "file" and not parts.netloc and Path(path).suffix.lower() in DOCUMENTS
                            and q.CGEventGetIntegerValueField(event, q.kCGMouseEventClickState) == 2):
                        recorder.feed("open_file", target=path)
                        return
            recorder.feed("press", loc)
            # Secure Event Input can suppress every subsequent key event, so the
            # field click itself must be enough to produce a handoff.
            if role in TEXT_FIELDS and secure(loc):
                recorder.feed("type", loc)

    def candidates(self, loc):
        root = attr(self.system, "AXFocusedApplication")
        app = self._app(root) if root is not None else None
        if not app or app.bundleIdentifier() != loc["bundle_id"]:
            return []
        window = attr(root, "AXFocusedWindow")
        title = _label(window, "AXTitle") if window else ""
        menu = loc["role"].startswith("AXMenu")
        start = attr(root, "AXMenuBar") if menu else window
        if start is None:
            return []
        queue = deque([(start, [], 0)])
        nodes = []
        deadline = time.monotonic() + 1.5
        for _ in range(1200):
            if not queue:
                return nodes
            if time.monotonic() > deadline:
                return []  # no ambiguous partial scans
            node, ancestors, idx = queue.popleft()
            role = attr(node, "AXRole")
            path = ancestors + [{"role": str(role), "index": idx}]
            if role == loc["role"]:
                candidate = describe(node, loc["bundle_id"], title, path)
                nodes.append(dict(candidate, node=node, pid=int(app.processIdentifier()), window_ref=window))
            if len(path) < 48:
                queue.extend((child, path, i) for i, child in enumerate(attr(node, "AXChildren") or []))
        return []

    def perform(self, step, node, args):
        action = step["action"]
        if action == "activate":
            apps = self.kit.NSRunningApplication.runningApplicationsWithBundleIdentifier_(args["bundle_id"])
            require(len(apps) == 1 and apps[0].activateWithOptions_(self.kit.NSApplicationActivateIgnoringOtherApps))
            return
        if action in ("open_file", "open_url"):
            if action == "open_file":
                path = Path(args["path"])
                require(path.resolve(strict=True) == path and path.is_file() and path.suffix.lower() in DOCUMENTS)
                url = self.kit.NSURL.fileURLWithPath_(str(path))
            else:
                url = self.kit.NSURL.URLWithString_(args["url"])
                require(url and url.scheme() == "https")
            require(self.kit.NSWorkspace.sharedWorkspace().openURL_(url))
            return
        element = node["node"]
        app = self._app(element)
        require(app and int(app.processIdentifier()) == node["pid"] and app.bundleIdentifier() == node["bundle_id"])
        require(not is_own_app(node["bundle_id"]) and frontmost_bundle_id() == node["bundle_id"])
        root = attr(self.system, "AXFocusedApplication")
        require(root is not None and attr(root, "AXFocusedWindow") == node["window_ref"])
        if action in ("key_chord", "set_value"):
            require(attr(self.system, "AXFocusedUIElement") == element)
            if action == "set_value":
                require(secure(node) == step["text"].startswith("{{secret:"))
                if secure(node):
                    # A page can label an ordinary input "password". That suffices to
                    # suppress recording but not to authorize a real credential write.
                    require(attr(element, "AXRole") == "AXSecureTextField"
                            or attr(element, "AXSubrole") == "AXSecureTextField"
                            or bool(attr(element, "AXProtectedContent")))
                require(self.ax.AXUIElementSetAttributeValue(element, "AXValue", args["text"]) == 0)
            else:
                mask = sum(flags(self.q)[m] for m in args["modifiers"])
                for down in (True, False):
                    event = self.q.CGEventCreateKeyboardEvent(None, KEYS[args["key"]], down)
                    self.q.CGEventSetFlags(event, mask)
                    self.q.CGEventPostToPid(node["pid"], event)
        elif action == "press" and node["role"] in TEXT_FIELDS:
            require(self.ax.AXUIElementSetAttributeValue(element, "AXFocused", True) == 0)
        else:
            require(self.ax.AXUIElementPerformAction(element, "AXScrollToVisible" if action == "scroll" else "AXPress") == 0)
