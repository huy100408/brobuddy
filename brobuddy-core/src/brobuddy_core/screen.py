"""
Screen capture, frame downscaling, and vision encoding pipeline for macOS.
Supports Pillow (PIL) when installed, and native macOS `sips` + `screencapture` when running standalone.
"""

from __future__ import annotations

import base64
import io
import os
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass
from typing import Any, Dict, Optional, Tuple

try:
    from PIL import Image  # type: ignore
except ImportError:
    Image = None  # type: ignore

try:
    import mss  # type: ignore
except ImportError:
    mss = None  # type: ignore

try:
    import Quartz  # type: ignore
except ImportError:
    Quartz = None  # type: ignore


@dataclass
class ScreenFrame:
    image: Any  # PIL.Image.Image or path/raw bytes
    width: int
    height: int
    timestamp: float
    raw_png_bytes: Optional[bytes] = None
    available: bool = True


class ScreenVisionPipeline:
    """Manages high-frequency screen capture, downscaling for LLM vision and WebSocket streaming."""

    def __init__(self, capture_cursor: bool = True) -> None:
        self.capture_cursor = capture_cursor
        self._sct = mss.mss() if mss is not None else None

    def check_permissions(self) -> bool:
        """Verify macOS Screen Recording permissions (TCC)."""
        if sys.platform != "darwin":
            return True  # Windows has no screen-recording permission gate
        if Quartz is not None and hasattr(Quartz, "CGPreflightScreenCaptureAccess"):
            return bool(Quartz.CGPreflightScreenCaptureAccess())
        from brobuddy_core.macos_permissions import screen_recording_allowed

        allowed = screen_recording_allowed()
        if allowed is not None:
            return allowed
        # Fallback: test running screencapture briefly
        try:
            with tempfile.NamedTemporaryFile(suffix=".png", delete=True) as tmp:
                res = subprocess.run(
                    ["/usr/sbin/screencapture", "-x", "-m", tmp.name],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    timeout=3,
                )
                return res.returncode == 0 and os.path.exists(tmp.name) and os.path.getsize(tmp.name) > 0
        except Exception:
            return False

    def capture_full_screen(self) -> ScreenFrame:
        """Capture the primary display screen frame using mss, Quartz, or screencapture.

        Keeps a persistent mss handle (created once in __init__) — re-creating
        it per frame was a major source of the ~2fps streaming rate.
        """
        now = time.time()

        # Method 0 (macOS): the primary display without BroBuddy's own windows, so the agent never sees
        # (or reasons about) its own HUD, island or chat window. None when none is on screen.
        if sys.platform == "darwin" and Quartz is not None and Image is not None:
            try:
                from brobuddy_core.tools.pointer import _image_without_brobuddy
                cg_image = _image_without_brobuddy(Quartz.CGDisplayBounds(Quartz.CGMainDisplayID()))
                if cg_image is not None:
                    width, height = Quartz.CGImageGetWidth(cg_image), Quartz.CGImageGetHeight(cg_image)
                    data = Quartz.CGDataProviderCopyData(Quartz.CGImageGetDataProvider(cg_image))
                    pil_img = Image.frombuffer("RGBA", (width, height), data, "raw", "BGRA",
                                               Quartz.CGImageGetBytesPerRow(cg_image), 1).convert("RGB")
                    return ScreenFrame(image=pil_img, width=width, height=height, timestamp=now)
            except Exception:
                pass

        # Method 1: mss (Fastest memory-mapped capture with PIL)
        if self._sct is not None and Image is not None:
            try:
                monitor = self._sct.monitors[1] if len(self._sct.monitors) > 1 else self._sct.monitors[0]
                sct_img = self._sct.grab(monitor)
                pil_img = Image.frombytes("RGB", sct_img.size, sct_img.bgra, "raw", "BGRX")
                return ScreenFrame(image=pil_img, width=pil_img.width, height=pil_img.height, timestamp=now)
            except Exception:
                pass

        # Method 2: Native Quartz Display API with PIL
        if Quartz is not None and Image is not None:
            try:
                main_display = Quartz.CGMainDisplayID()
                cg_image = Quartz.CGDisplayCreateImage(main_display)
                if cg_image is not None:
                    width = Quartz.CGImageGetWidth(cg_image)
                    height = Quartz.CGImageGetHeight(cg_image)
                    provider = Quartz.CGImageGetDataProvider(cg_image)
                    data = Quartz.CGDataProviderCopyData(provider)
                    pil_img = Image.frombuffer("RGBA", (width, height), data, "raw", "BGRA", 0, 1).convert("RGB")
                    return ScreenFrame(image=pil_img, width=width, height=height, timestamp=now)
            except Exception:
                pass

        # Method 3: macOS native screencapture CLI (Works everywhere on macOS)
        with tempfile.NamedTemporaryFile(suffix=".png", delete=False) as tmp:
            tmp_path = tmp.name
        try:
            cmd = ["/usr/sbin/screencapture", "-x"]
            if self.capture_cursor:
                cmd.append("-C")
            cmd.append(tmp_path)
            res = subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5)

            if res.returncode == 0 and os.path.exists(tmp_path) and os.path.getsize(tmp_path) > 0:
                with open(tmp_path, "rb") as f:
                    png_bytes = f.read()

                if Image is not None:
                    with Image.open(tmp_path) as img:
                        pil_img = img.convert("RGB")
                    return ScreenFrame(
                        image=pil_img,
                        width=pil_img.width,
                        height=pil_img.height,
                        timestamp=now,
                        raw_png_bytes=png_bytes,
                    )
                else:
                    # Query width and height using sips
                    res_sips = subprocess.run(
                        ["/usr/bin/sips", "-g", "pixelWidth", "-g", "pixelHeight", tmp_path],
                        capture_output=True,
                        text=True,
                    )
                    w, h = 1920, 1080
                    for line in res_sips.stdout.splitlines():
                        if "pixelWidth" in line:
                            w = int(line.split(":")[-1].strip())
                        elif "pixelHeight" in line:
                            h = int(line.split(":")[-1].strip())

                    return ScreenFrame(
                        image=tmp_path,
                        width=w,
                        height=h,
                        timestamp=now,
                        raw_png_bytes=png_bytes,
                    )
        except Exception:
            pass
        finally:
            if os.path.exists(tmp_path):
                try:
                    os.unlink(tmp_path)
                except OSError:
                    pass

        # Method 4: Fallback blank screen frame (used when headless or permissions not yet granted)
        if Image is not None:
            blank = Image.new("RGB", (1920, 1080), color=(20, 20, 25))
            return ScreenFrame(image=blank, width=1920, height=1080, timestamp=now, available=False)
        else:
            dummy_png = b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x07\x80\x00\x00\x048\x08\x02\x00\x00\x00\xee\xbbV\xb9\x00\x00\x00\x19IDATx^\xed\xc1\x01\x01\x00\x00\x00\x82 \xff\xafnH@\x01\x00\x00\x00\x00IEND\xaeB`\x82"
            return ScreenFrame(image=None, width=1920, height=1080, timestamp=now, raw_png_bytes=dummy_png, available=False)

    def encode_for_vision(
        self,
        frame: ScreenFrame,
        max_dimension: int = 1280,
        quality: int = 80,
    ) -> Tuple[str, str]:
        """Resize and compress screen frame for LLM multimodal vision analysis."""
        if Image is not None and hasattr(frame.image, "resize"):
            img = frame.image
            w, h = img.size
            if max(w, h) > max_dimension:
                if w >= h:
                    new_w = max_dimension
                    new_h = int(h * (max_dimension / w))
                else:
                    new_h = max_dimension
                    new_w = int(w * (max_dimension / h))
                img = img.resize((new_w, new_h), Image.Resampling.LANCZOS)

            buffer = io.BytesIO()
            img.save(buffer, format="JPEG", quality=quality, optimize=True)
            b64_str = base64.b64encode(buffer.getvalue()).decode("ascii")
            return b64_str, "image/jpeg"

        # macOS sips fallback
        with tempfile.NamedTemporaryFile(suffix=".png", delete=False) as in_tmp, \
             tempfile.NamedTemporaryFile(suffix=".jpg", delete=False) as out_tmp:
            in_path = in_tmp.name
            out_path = out_tmp.name

        try:
            if frame.raw_png_bytes:
                with open(in_path, "wb") as f:
                    f.write(frame.raw_png_bytes)
            else:
                subprocess.run(["/usr/sbin/screencapture", "-x", "-m", in_path], check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            
            res = subprocess.run(
                ["/usr/bin/sips", "-Z", str(max_dimension), "-s", "format", "jpeg", in_path, "--out", out_path],
                check=False,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            if res.returncode == 0 and os.path.exists(out_path):
                with open(out_path, "rb") as f:
                    jpeg_bytes = f.read()
                if jpeg_bytes:
                    return base64.b64encode(jpeg_bytes).decode("ascii"), "image/jpeg"
            return "", "image/jpeg"
        finally:
            for p in (in_path, out_path):
                if os.path.exists(p):
                    try:
                        os.unlink(p)
                    except OSError:
                        pass

    def encode_for_stream(
        self,
        frame: ScreenFrame,
        scale: float = 0.5,
        quality: int = 65,
    ) -> bytes:
        """Fast downscaling and compression for low-latency WebSocket live streaming to iOS.

        Speed notes: BILINEAR + optimize=False keeps a 2560px frame under
        ~15ms on Apple Silicon. Chroma subsampling 4:2:0 (2, 2) halves
        byte size with no visible loss on a phone screen.
        """
        if Image is not None and hasattr(frame.image, "resize"):
            img = frame.image
            if scale != 1.0:
                new_w = max(1, int(img.width * scale))
                new_h = max(1, int(img.height * scale))
                img = img.resize((new_w, new_h), Image.Resampling.BILINEAR)

            buffer = io.BytesIO()
            img.save(
                buffer, format="JPEG", quality=quality,
                optimize=False, progressive=False, subsampling=2,
            )
            return buffer.getvalue()

        # sips fallback
        max_dim = max(1, int(max(frame.width, frame.height) * scale))
        with tempfile.NamedTemporaryFile(suffix=".png", delete=False) as in_tmp, \
             tempfile.NamedTemporaryFile(suffix=".jpg", delete=False) as out_tmp:
            in_path = in_tmp.name
            out_path = out_tmp.name

        try:
            if frame.raw_png_bytes:
                with open(in_path, "wb") as f:
                    f.write(frame.raw_png_bytes)
            res = subprocess.run(
                ["/usr/bin/sips", "-Z", str(max_dim), "-s", "format", "jpeg", "-s", "formatOptions", str(quality), in_path, "--out", out_path],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            if res.returncode == 0 and os.path.exists(out_path):
                with open(out_path, "rb") as f:
                    data = f.read()
                    if data:
                        return data
        except Exception:
            pass
        finally:
            for p in (in_path, out_path):
                if os.path.exists(p):
                    try:
                        os.unlink(p)
                    except OSError:
                        pass

        # Return standard 1x1 valid JPEG fallback bytes
        return b"\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01\x01\x01\x00H\x00H\x00\x00\xff\xdb\x00C\x00\x08\x06\x06\x07\x06\x05\x08\x07\x07\x07\t\t\x08\n\x0c\x14\r\x0c\x0b\x0b\x0c\x19\x12\x13\x0f\x14\x1d\x1a\x1f\x1e\x1d\x1a\x1c\x1c $.' \",#\x1c\x1c(7),01444\x1f'9=82<.342\xff\xc0\x00\x0b\x08\x00\x01\x00\x01\x01\x01\x11\x00\xff\xc4\x00\x1f\x00\x00\x01\x05\x01\x01\x01\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x01\x02\x03\x04\x05\x06\x07\x08\t\n\x0b\xff\xda\x00\x08\x01\x01\x00\x00?\x00\xbf\x00\xff\xd9"

    def crop_region_base64(
        self,
        frame: ScreenFrame,
        box: Dict[str, int],  # {x, y, width, height}
        pad: int = 40,
    ) -> str:
        """Extract a highlighted crop around a targeted action region for user approval inspection."""
        x = max(0, box.get("x", 0) - pad)
        y = max(0, box.get("y", 0) - pad)
        w = box.get("width", 100) + (pad * 2)
        h = box.get("height", 100) + (pad * 2)

        if Image is not None and hasattr(frame.image, "crop"):
            x2 = min(frame.width, x + w)
            y2 = min(frame.height, y + h)
            crop = frame.image.crop((x, y, x2, y2))
            buffer = io.BytesIO()
            crop.save(buffer, format="JPEG", quality=85)
            return base64.b64encode(buffer.getvalue()).decode("ascii")

        # Fallback sips crop
        with tempfile.NamedTemporaryFile(suffix=".png", delete=False) as in_tmp, \
             tempfile.NamedTemporaryFile(suffix=".jpg", delete=False) as out_tmp:
            in_path = in_tmp.name
            out_path = out_tmp.name

        try:
            if frame.raw_png_bytes:
                with open(in_path, "wb") as f:
                    f.write(frame.raw_png_bytes)
            subprocess.run(
                ["/usr/bin/sips", "-c", str(h), str(w), "-s", "format", "jpeg", in_path, "--out", out_path],
                check=True,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            with open(out_path, "rb") as f:
                return base64.b64encode(f.read()).decode("ascii")
        finally:
            for p in (in_path, out_path):
                if os.path.exists(p):
                    try:
                        os.unlink(p)
                    except OSError:
                        pass
