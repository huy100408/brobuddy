"""Passive, bounded recording. Store field *kinds*, never keystrokes or AXValue."""
from __future__ import annotations

import threading
import time

from brobuddy_core import macos_permissions
from brobuddy_core.security.frontmost import is_own_app
from brobuddy_core.security.secrets import redact_text
from .compiler import TEXT_FIELDS, kind, secure


class Recorder:
    def __init__(self, changed=lambda n: None):
        self.steps = []
        self.changed = changed
        self.active_bundle = None

    def feed(self, action: str, locator=None, *, text="", key="", modifiers=(), target=""):
        loc = locator or {}
        if is_own_app(loc.get("bundle_id")):
            return
        if action == "activate":
            if is_own_app(target) or self.active_bundle == target:
                return
            self.active_bundle = target
        if loc and self.active_bundle and loc["bundle_id"] != self.active_bundle:
            self.feed("activate", target=loc["bundle_id"])
        step = {"action": action, "timestamp": time.time()}
        sensitive = secure(loc)
        if loc:
            fields = ("role", "bundle_id", "subrole", "window", "identifier", "title", "description")
            clean = {k: redact_text(str(loc[k]))[:256] for k in fields if loc.get(k)}
            if loc.get("path"):
                clean["path"] = [{"role": p["role"], "index": p["index"]} for p in loc["path"]]
            if sensitive:
                clean["secure"] = True
                for k in ("title", "description", "identifier"):
                    clean.pop(k, None)
            step["locator"] = clean
        if action in ("type", "set_value"):
            if loc.get("role") not in TEXT_FIELDS:
                return
            category = "secret" if sensitive else kind(text)
            prev = self.steps[-1] if self.steps else {}
            if prev.get("action") == "set_value" and prev["locator"] == clean:
                prior = prev["kind"]
                if category != prior:
                    prev["kind"] = "email" if "email" in (prior, category) else "text"
                return
            step.update(action="set_value", kind=category)
            if sensitive:
                step["text"] = "{{secret:field%d}}" % (len(self.steps) + 1)
        elif action == "key_chord":
            if sensitive and key not in ("tab", "return", "escape"):
                return
            step.update(key=key, modifiers=list(modifiers))
        elif action in ("open_url", "open_file", "activate"):
            step["target"] = target
        elif action == "scroll" and self.steps and self.steps[-1].get("action") == action and self.steps[-1]["locator"] == clean:
            return
        if len(self.steps) >= 200:
            raise ValueError("Recording exceeds 200 steps")
        self.steps.append(step)
        self.changed(len(self.steps))


class EventTap:
    """One passive session, bounded even if the initiating client disappears."""
    def __init__(self, recorder, expired=lambda: None, duration=300):
        self.recorder, self.expired, self.duration = recorder, expired, duration
        self.allowed = lambda: True
        self._stop = threading.Event()
        self._ready = threading.Event()
        self._thread = threading.Thread(target=self._run, daemon=True, name="BroBuddy Watch-and-Learn")
        self.error = None

    def start(self):
        if macos_permissions.accessibility_trusted() is not True:
            raise PermissionError(macos_permissions.accessibility_error())
        if macos_permissions.input_monitoring_allowed() is not True:
            raise PermissionError("Enable Input Monitoring in System Settings > Privacy & Security for "
                                  + macos_permissions.responsible_process_name() + ", then restart BroBuddy.")
        from .ax import MacAX
        self.ax = MacAX()
        self._thread.start()
        if not self._ready.wait(4) or self.error:
            self._stop.set()
            raise RuntimeError(self.error or "Could not start Input Monitoring")

    def stop(self):
        self._stop.set()
        if self._thread.ident is not None:
            self._thread.join(timeout=4)
        if self.error or self._thread.is_alive():
            raise RuntimeError(self.error or "Recording could not be finalized")
        return self.recorder.steps

    def _run(self):
        q, tap = self.ax.q, None
        events = (q.kCGEventLeftMouseDown, q.kCGEventKeyDown, q.kCGEventScrollWheel)

        def listen(proxy, typ, event, ref):
            if typ not in events:
                self.error = "Input Monitoring interrupted; recording discarded"
            elif not self._stop.is_set() and self.allowed():
                # The OS event never leaves this callback, including on a secure field.
                # Fail closed if Accessibility stalls and macOS disables the tap.
                try:
                    self.ax.record(self.recorder, typ, event)
                except Exception:
                    self.error = "Accessibility event failed; demonstration discarded"
            return event

        try:
            import objc
            tap = q.CGEventTapCreate(q.kCGSessionEventTap, q.kCGHeadInsertEventTap,
                                     q.kCGEventTapOptionListenOnly, sum(1 << k for k in events), listen, None)
            if not tap:
                self.error = "Cannot start event tap. Check Accessibility and Input Monitoring."
                return
            source = q.CFMachPortCreateRunLoopSource(None, tap, 0)
            q.CFRunLoopAddSource(q.CFRunLoopGetCurrent(), source, q.kCFRunLoopDefaultMode)
            q.CGEventTapEnable(tap, True)
            self._ready.set()
            deadline = time.monotonic() + self.duration
            while not self._stop.is_set() and not self.error and self.allowed() and time.monotonic() < deadline:
                with objc.autorelease_pool():
                    q.CFRunLoopRunInMode(q.kCFRunLoopDefaultMode, 0.08, True)
                    if not self._stop.is_set():
                        from .ax import attr
                        node = attr(self.ax.system, "AXFocusedApplication")
                        app = self.ax._app(node) if node is not None else None
                        if app and app.bundleIdentifier():
                            self.recorder.feed("activate", target=str(app.bundleIdentifier()))
        except Exception:
            self.error = "Accessibility recording failed; demonstration discarded"
        finally:
            if tap:
                q.CGEventTapEnable(tap, False)
                q.CFMachPortInvalidate(tap)
            self._ready.set()
            if not self._stop.is_set():
                self.expired()
