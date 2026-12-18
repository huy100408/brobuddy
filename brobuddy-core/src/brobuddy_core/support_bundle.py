"""
Support bundle: a zip the user saves themselves (never uploaded) with doctor results,
versions, recent logs, redacted settings and crash report *names*.

Everything that goes in passes ``redact_support``: the shared secret rules from
``security.secrets`` plus e-mail addresses, long opaque tokens (server/pairing tokens,
Fish Audio keys), ``key=value`` credentials, known secret values, and the home folder
(``/Users/<you>`` becomes ``~``).
"""

from __future__ import annotations

import io
import json
import platform
import re
import subprocess
import sys
import zipfile
from collections import deque
from pathlib import Path
from typing import Any, Iterable, Optional

from brobuddy_core.branding import support_dir
from brobuddy_core.security.secrets import redact_data, redact_text

LOG_LINES = 2000
CRASH_LIMIT = 5
CRASH_BYTES = 256 * 1024
APP_LOG_PREDICATE = 'subsystem == "com.brobuddy.app" OR process == "BroBuddyApp"'

_EXTRA = [
    (re.compile(r"(?i)\b(api[_-]?key|token|secret|password|passwd|authorization|x-brobuddy-token|x-jarvis-token)"
                r"(\"?\s*[:=]\s*\"?)(?:bearer\s+)?([^\s\"',;]{6,})"), r"\1\2[REDACTED]"),
    (re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"), "[REDACTED_EMAIL]"),
    # Opaque tokens: token_urlsafe(32) server/pairing tokens, Fish Audio's 32-hex keys, hashes.
    (re.compile(r"(?<![A-Za-z0-9_\-])[A-Za-z0-9_\-]{32,}(?![A-Za-z0-9_\-])"), "[REDACTED_LONG_TOKEN]"),
]
_USERS = re.compile(r"/Users/[^/\s\"']+")


def scrub_home(text: str, home: Optional[str] = None) -> str:
    """``/Users/brian/x`` -> ``~/x``; any other user's folder -> ``/Users/<user>``."""
    home = (home or str(Path.home())).rstrip("/")
    if home and home != "/":
        text = text.replace(home, "~")
    return _USERS.sub("/Users/<user>", text)


def redact_string(text: str, known: Iterable[str] = (), home: Optional[str] = None) -> str:
    for secret in known:
        if secret and len(secret) >= 6:
            text = text.replace(secret, "[REDACTED]")
    text = redact_text(text)
    for pattern, repl in _EXTRA:
        text = pattern.sub(repl, text)
    return scrub_home(text, home)


def redact_support(data: Any, known: Iterable[str] = (), home: Optional[str] = None) -> Any:
    """Key-name redaction from ``redact_data`` (token/secret/... fields), then every string."""
    known = tuple(known)
    data = redact_data(data)

    def walk(v: Any) -> Any:
        if isinstance(v, str):
            return redact_string(v, known, home)
        if isinstance(v, dict):
            return {redact_string(str(k), known, home): walk(x) for k, x in v.items()}
        if isinstance(v, list):
            return [walk(x) for x in v]
        return v

    return walk(data)


def tail(path: Path, lines: int = LOG_LINES) -> Optional[str]:
    try:
        with path.open("r", encoding="utf-8", errors="replace") as f:
            return "".join(deque(f, maxlen=lines))
    except OSError:
        return None


def server_log_paths(home: Optional[Path] = None) -> list[Path]:
    base = support_dir(home) / "server"
    return [base / "server.stderr.log", base / "server.stdout.log", Path("/tmp/brobuddy_server.log")]


def app_log(run=subprocess.run, lines: int = LOG_LINES) -> Optional[str]:
    """Last hour of the Mac app's unified-log entries (read-only `log show`)."""
    if sys.platform != "darwin":
        return None
    try:
        r = run(["/usr/bin/log", "show", "--last", "1h", "--style", "compact", "--predicate", APP_LOG_PREDICATE],
                capture_output=True, text=True, timeout=25, stdin=subprocess.DEVNULL)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return "\n".join(r.stdout.splitlines()[-lines:]) if r.returncode == 0 else None


def crash_reports(home: Optional[Path] = None) -> list[Path]:
    folder = (home or Path.home()) / "Library" / "Logs" / "DiagnosticReports"
    try:
        found = [p for p in folder.iterdir() if p.is_file() and p.name.lower().startswith(("brobuddy", "jarvis"))]
    except OSError:
        return []
    return sorted(found, key=lambda p: p.stat().st_mtime, reverse=True)


ABOUT = {
    "README.txt": ("What this bundle is and what was removed", "Gói này là gì và đã bỏ những gì"),
    "doctor.json": ("Check my setup results", "Kết quả Kiểm tra thiết lập"),
    "versions.json": ("BroBuddy, macOS and Python versions", "Phiên bản BroBuddy, macOS và Python"),
    "settings.json": ("Settings, with keys, tokens and your name removed", "Cài đặt, đã bỏ khóa, mã và tên của bạn"),
    "logs/app.log": ("Recent app log (last hour)", "Nhật ký ứng dụng gần đây (1 giờ)"),
    "crash-reports.txt": ("Names of crash reports only", "Chỉ tên các báo cáo lỗi"),
}


def build(doctor: dict, versions: dict, settings: Any, *, crash_contents: bool = False,
          known: Iterable[str] = (), home: Optional[Path] = None, log_runner=subprocess.run) -> dict[str, bytes]:
    """name -> redacted bytes. Pure apart from reading the logs and crash folder."""
    known = tuple(known)
    hs = str(home) if home else None
    red = lambda v: redact_support(v, known, hs)  # noqa: E731
    txt = lambda s: redact_string(s, known, hs).encode("utf-8")  # noqa: E731
    files: dict[str, bytes] = {
        "doctor.json": json.dumps(red(doctor), ensure_ascii=False, indent=2).encode(),
        "versions.json": json.dumps(red(versions), ensure_ascii=False, indent=2).encode(),
        "settings.json": json.dumps(red(settings), ensure_ascii=False, indent=2).encode(),
    }
    for path in server_log_paths(home):
        text = tail(path)
        if text:
            files[f"logs/{path.name}"] = txt(text)
    app = app_log(log_runner)
    if app:
        files["logs/app.log"] = txt(app)
    crashes = crash_reports(home)
    files["crash-reports.txt"] = txt("\n".join(p.name for p in crashes) or "(none)")
    if crash_contents:
        for p in crashes[:CRASH_LIMIT]:
            try:
                files[f"crashes/{p.name}"] = txt(p.read_bytes()[:CRASH_BYTES].decode("utf-8", "replace"))
            except OSError:
                pass
    files["README.txt"] = (
        "BroBuddy support bundle\n\nMade on your Mac and saved where you chose. BroBuddy never uploads it.\n"
        "Removed before saving: API keys, tokens, passwords, e-mail addresses, long secret-looking strings,\n"
        "and your home folder name (shown as ~).\n"
        + ("Crash report contents are included (you ticked the box).\n" if crash_contents else
           "Crash reports are listed by name only.\n")).encode()
    return files


def preview(files: dict[str, bytes]) -> list[dict]:
    out = []
    for name in sorted(files):
        en, vi = ABOUT.get(name) or (("Server log (last 2000 lines)", "Nhật ký máy chủ (2000 dòng cuối)") if name.startswith("logs/")
                                     else ("Crash report, redacted", "Báo cáo lỗi, đã che") if name.startswith("crashes/")
                                     else ("", ""))
        out.append({"name": name, "bytes": len(files[name]), "about": en, "about_vi": vi})
    return out


def to_zip(files: dict[str, bytes]) -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as z:
        for name, data in sorted(files.items()):
            z.writestr(f"brobuddy-support/{name}", data)
    return buf.getvalue()


def summary(doctor: dict, versions: dict) -> str:
    """Short text for "Copy support info" (already redacted inputs)."""
    lines = ["BroBuddy support info"]
    lines += [f"{k}: {v}" for k, v in versions.items()]
    for c in doctor.get("checks", []):
        lines.append(f"[{c.get('status')}] {c.get('title')}: {c.get('detail')}")
    return "\n".join(lines)


def versions(running: Optional[str], installed: Optional[str], server: str, app: Optional[str] = None) -> dict:
    return {"brobuddy_running": running or "dev", "brobuddy_installed": installed or "dev", "server": server,
            "app": app or "unknown", "macos": platform.mac_ver()[0] or platform.platform(),
            "python": platform.python_version(), "arch": platform.machine()}


def load_settings_file(path: Optional[Path] = None) -> Any:
    path = path or support_dir() / "server" / "provider-settings.json"
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


__all__ = ["build", "preview", "to_zip", "summary", "redact_support", "redact_string", "scrub_home", "versions",
           "load_settings_file"]
