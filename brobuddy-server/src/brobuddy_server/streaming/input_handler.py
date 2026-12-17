"""
Remote input event handler for BroBuddy Screen WebSocket (/ws/screen).
Translates touch gestures, mouse movements, scrolling, and keyboard actions from iOS to macOS.
"""

from __future__ import annotations

import sys
from pathlib import Path
from typing import Any, Dict, Optional, Tuple

# Ensure brobuddy-core is importable
_core_src = Path(__file__).resolve().parent.parent.parent.parent / "brobuddy-core" / "src"
if str(_core_src) not in sys.path and _core_src.exists():
    sys.path.insert(0, str(_core_src))

from brobuddy_core.tools.input import InputController


class RemoteInputHandler:
    """Translates remote events from the mobile companion app into native macOS input."""

    def __init__(self, input_controller: Optional[InputController] = None) -> None:
        self.input = input_controller or InputController()

    def _resolve_coordinates(
        self,
        raw_x: float,
        raw_y: float,
        is_normalized: bool,
        screen_size: Tuple[int, int],
    ) -> Tuple[int, int]:
        """Convert normalized (0.0-1.0) or raw coordinates into integer screen pixels."""
        screen_w, screen_h = screen_size
        if is_normalized:
            clamped_x = max(0.0, min(1.0, float(raw_x)))
            clamped_y = max(0.0, min(1.0, float(raw_y)))
            return int(clamped_x * screen_w), int(clamped_y * screen_h)
        return int(raw_x), int(raw_y)

    async def handle_event(self, data: Dict[str, Any], screen_size: Tuple[int, int] = (1920, 1080)) -> Dict[str, Any]:
        """Process a remote input event payload and trigger the corresponding macOS input."""
        event_type = data.get("type", "")

        # 1. Tap / Click
        if event_type in ("tap", "click"):
            raw_x = data.get("x", 0)
            raw_y = data.get("y", 0)
            is_norm = data.get("normalized", (isinstance(raw_x, float) and 0.0 <= raw_x <= 1.0))
            x, y = self._resolve_coordinates(raw_x, raw_y, is_norm, screen_size)
            button = data.get("button", "left").lower()
            double_click = bool(data.get("double", False) or data.get("clicks", 1) == 2)

            res = await self.input.click(x=x, y=y, button=button, double_click=double_click)
            return {"status": "ok", "action": "click", "x": x, "y": y, "button": button, "result": res}

        # 2. Mouse Move / Cursor Hover
        elif event_type == "move":
            raw_x = data.get("x", 0)
            raw_y = data.get("y", 0)
            is_norm = data.get("normalized", (isinstance(raw_x, float) and 0.0 <= raw_x <= 1.0))
            x, y = self._resolve_coordinates(raw_x, raw_y, is_norm, screen_size)
            res = await self.input.move(x=x, y=y)
            return {"status": "ok", "action": "move", "x": x, "y": y, "result": res}

        # 3. Drag Gesture
        elif event_type == "drag":
            raw_from_x = data.get("from_x", 0)
            raw_from_y = data.get("from_y", 0)
            raw_to_x = data.get("to_x", 0)
            raw_to_y = data.get("to_y", 0)
            is_norm = data.get("normalized", (isinstance(raw_from_x, float) and 0.0 <= raw_from_x <= 1.0))

            from_x, from_y = self._resolve_coordinates(raw_from_x, raw_from_y, is_norm, screen_size)
            to_x, to_y = self._resolve_coordinates(raw_to_x, raw_to_y, is_norm, screen_size)
            button = data.get("button", "left").lower()
            duration = float(data.get("duration", 0.3))

            res = await self.input.drag(from_x=from_x, from_y=from_y, to_x=to_x, to_y=to_y, button=button, duration=duration)
            return {"status": "ok", "action": "drag", "from": (from_x, from_y), "to": (to_x, to_y), "result": res}

        # 4. Two-Finger Scroll
        elif event_type == "scroll":
            dx = int(data.get("dx", 0))
            dy = int(data.get("dy", 0))
            res = await self.input.scroll(dx=dx, dy=dy)
            return {"status": "ok", "action": "scroll", "dx": dx, "dy": dy, "result": res}

        # 5. Type Text
        elif event_type in ("type_text", "type"):
            text = str(data.get("text", ""))
            res = await self.input.type_text(text=text)
            return {"status": "ok", "action": "type_text", "length": len(text), "result": res}

        # 6. Key Press / Special Key
        elif event_type == "key":
            key = str(data.get("key", "")).lower()
            modifiers = [str(m).lower() for m in data.get("modifiers", [])]
            if modifiers:
                keys = modifiers + [key]
                res = await self.input.hotkey(keys=keys)
            else:
                res = await self.input.key_press(key=key)
            return {"status": "ok", "action": "key", "key": key, "modifiers": modifiers, "result": res}

        # 7. Hotkey Combo
        elif event_type == "hotkey":
            keys = [str(k).lower() for k in data.get("keys", [])]
            res = await self.input.hotkey(keys=keys)
            return {"status": "ok", "action": "hotkey", "keys": keys, "result": res}

        # 8. Heartbeat Ping
        elif event_type == "ping":
            return {"status": "ok", "action": "pong", "timestamp": data.get("timestamp")}

        return {"status": "error", "message": f"Unsupported event type: '{event_type}'"}
