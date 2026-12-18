"""Resolve PyObjC's lazy macOS symbols once, on one thread.

PyObjC's lazy framework modules are not thread-safe: two threads resolving the same name at once
(for example the screen watcher and a walkthrough snapshot both calling CGWindowListCopyWindowInfo)
can raise ``KeyError`` from ``objc._lazyimport``. Call :func:`warm` before starting worker threads.
``tests/test_macos_symbols.py`` keeps ``NAMES`` in step with the names used in the code.
"""
from __future__ import annotations

import sys
import threading

NAMES = {
    "Quartz": (
        "CGDataProviderCopyData", "CGDisplayBounds", "CGDisplayCreateImage", "CGEventCreate",
        "CGEventCreateKeyboardEvent", "CGEventCreateMouseEvent", "CGEventCreateScrollWheelEvent2",
        "CGEventGetLocation", "CGEventKeyboardSetUnicodeString", "CGEventPost", "CGEventSetFlags",
        "CGEventSetIntegerValueField", "CGGetActiveDisplayList", "CGGetDisplaysWithPoint", "CGImageGetBytesPerRow",
        "CGImageGetDataProvider", "CGImageGetHeight", "CGImageGetWidth", "CGMainDisplayID", "CGPoint",
        "CGPreflightScreenCaptureAccess", "CGRectMake", "CGSessionCopyCurrentDictionary",
        "CGWindowListCopyWindowInfo", "CGWindowListCreateImage", "CGWindowListCreateImageFromArray",
        "kCGEventFlagMaskAlternate", "kCGEventFlagMaskCommand", "kCGEventFlagMaskControl", "kCGEventFlagMaskShift",
        "kCGEventLeftMouseDown", "kCGEventLeftMouseDragged", "kCGEventLeftMouseUp", "kCGEventMouseMoved",
        "kCGEventRightMouseDown", "kCGEventRightMouseUp", "kCGHIDEventTap", "kCGMouseButtonLeft",
        "kCGMouseButtonRight", "kCGMouseEventClickState", "kCGNullWindowID", "kCGScrollEventUnitLine",
        "kCGWindowImageDefault", "kCGWindowListExcludeDesktopElements", "kCGWindowListOptionOnScreenOnly",
        "PDFDocument",
    ),
    "ApplicationServices": (
        "AXIsProcessTrusted", "AXUIElementCopyAttributeValue", "AXUIElementCopyElementAtPosition",
        "AXUIElementCreateApplication", "AXUIElementCreateSystemWide", "AXUIElementSetAttributeValue",
        "AXUIElementSetMessagingTimeout", "AXValueGetValue", "AXUIElementCopyMultipleAttributeValues", "AXValueGetType", "AXValueGetTypeID", "kAXValueCGPointType", "kAXValueCGSizeType",
    ),
    "AppKit": ("NSRunningApplication", "NSScreen", "NSURL", "NSWorkspace"),
}

_lock = threading.Lock()
_done = False


def warm() -> None:
    """Resolve every name in NAMES once. Safe to call from any thread, any number of times."""
    global _done
    if _done or sys.platform != "darwin":
        return
    with _lock:
        if _done:
            return
        for module_name, names in NAMES.items():
            try:
                module = __import__(module_name)
            except Exception:
                continue
            for name in names:
                try:
                    getattr(module, name)
                except Exception:
                    pass  # missing on this macOS version: the caller handles it as before
        _done = True
