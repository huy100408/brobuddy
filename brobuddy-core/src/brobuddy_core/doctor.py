"""
"Check my setup": a dozen quick health checks with friendly EN/VI rows and one-click fixes.

Every check is a small pure function over values a ``Probes`` object gathers, so tests
swap in fakes for macOS, the network, the Keychain and the AI. Nothing here prints or
returns a secret: Keychain lookups read metadata only (never ``-w``), tokens are never
echoed, and every detail string passes through support redaction before it leaves.

Run from a terminal: ``brobuddy doctor`` (``python -m brobuddy_core.doctor``). It asks the
running server (master token from ~/.brobuddy/server_token) and falls back to the checks it
can do on its own when the server is down.
"""

from __future__ import annotations

import asyncio
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.request
from dataclasses import dataclass, field
from email.utils import parsedate_to_datetime
from pathlib import Path
from typing import Any, Awaitable, Callable, Optional

from brobuddy_core.branding import data_dir, legacy_data_dir, support_dir

OK, WARN, FAIL, SKIP = "ok", "warn", "fail", "skip"
ORDER = {FAIL: 0, WARN: 1, SKIP: 2, OK: 3}

UPDATE_SITE = "https://huy100408.github.io/jarvis-install"
# Same key as scripts/update-public-key.pem (a test keeps them identical).
UPDATE_PUBKEY = """-----BEGIN PUBLIC KEY-----
MIIBojANBgkqhkiG9w0BAQEFAAOCAY8AMIIBigKCAYEAvgIvLaWJXZ9Mz8HhRE9j
lZRbNWOP48MCgjdD7LwlSgAO4kT9K5fGwML1LYcPnC+TPXtzEygcHeDuqDnD3MT2
sZtgMS+5m7KlZV2b2kJw84xJylSnzsFqaXmzbvXgRo4+xSwd+9QFw+srgfh9qDj1
NYNj4i6Mu/l+2jjgEjq3pjD5b7dsiH7ERuYXuIjzwaopBS8x/U17BeDvaj5VeIVI
NQ9unCaC26upDllCzzQET91T22g799QcQ88kSO4beDNMAF74Jt/b1WqhHjyROYc9
n1HO95xBPr8FyZ8o+evETp5A+yDNXjstsOstHzTgvR46QRl8wEMlE+Xs1f3K+NiZ
yogcL5W0kIArkgcUIg37K9J9q3X8YJeGX2oWWM/JQeUYF6FlVUfutjDftpqBZ3oa
FCuajkVKGIbj4d8/IVMY8wNNdiopef0MiJJNbN36Bp9OsCoiqE6Cl6lA3Yw4jKjF
8nQzyG05e9uCL6ITpqsrwEGQAmaLAEHQugqesulBJ8ZlAgMBAAE=
-----END PUBLIC KEY-----
"""

WHISPER_SHA256 = "79283fc1f9fe12ca3248543fbd54b73292164d8df5a16e095e2bceeaaabddf57"
KEYCHAIN_ITEMS = (("com.jarvis.companion.auth", "jarvis_server_token"),)
PANE = "x-apple.systempreferences:com.apple.preference.security?"
GB = 1024 ** 3


def row(id: str, status: str, title: tuple[str, str], detail: tuple[str, str],
        fix: Optional[dict] = None) -> dict:
    """One result row. ``fix`` = {action, label, label_vi, url?} or None."""
    return {"id": id, "status": status, "title": title[0], "title_vi": title[1],
            "detail": detail[0], "detail_vi": detail[1], "fix": fix}


def fix(action: str, en: str, vi: str, url: Optional[str] = None) -> dict:
    out = {"action": action, "label": en, "label_vi": vi}
    if url:
        out["url"] = url
    return out


# ---------------------------------------------------------------- checks (pure)

def check_server(up: bool, running: Optional[str], installed: Optional[str], app: Optional[str]) -> dict:
    t = ("BroBuddy server", "Máy chủ BroBuddy")
    if not up:
        return row("server", FAIL, t, ("Not running, so BroBuddy can't think or act.",
                                       "Chưa chạy nên BroBuddy chưa nghĩ hay làm gì được."),
                   fix("restart_server", "Start server", "Bật máy chủ"))
    if installed and running and running != installed:
        return row("server", WARN, t, (f"Running {running}, but {installed} is installed. Restart to finish the update.",
                                       f"Đang chạy {running} nhưng đã cài {installed}. Khởi động lại để xong bản cập nhật."),
                   fix("restart_server", "Restart server", "Khởi động lại"))
    if app and installed and app != installed:
        return row("server", WARN, t, (f"The app is {app} but the server is {installed}. Quit and reopen BroBuddy.",
                                       f"Ứng dụng là {app} còn máy chủ là {installed}. Thoát rồi mở lại BroBuddy."),
                   fix("restart_server", "Restart server", "Khởi động lại"))
    v = running or installed or "dev"
    return row("server", OK, t, (f"Running, version {v}.", f"Đang chạy, phiên bản {v}."))


def check_loopback(host: str) -> dict:
    t = ("Private to this Mac", "Chỉ trong máy này")
    h = (host or "").strip("[]").lower()
    if h in ("127.0.0.1", "localhost", "::1"):
        return row("loopback", OK, t, ("Only apps on this Mac can reach the server.", "Chỉ ứng dụng trên máy này kết nối được."))
    return row("loopback", WARN, t, ("Remote access is on: devices on your network can reach the server (they still need a paired token).",
                                     "Truy cập từ xa đang bật: thiết bị trong mạng có thể kết nối (vẫn cần mã ghép)."),
               fix("open_remote_access", "Review remote access", "Xem truy cập từ xa"))


AI_FIX = fix("open_ai_settings", "Open AI settings", "Mở cài đặt AI")


_AI_NAMES = {"claude_cli": "Claude Code", "codex_cli": "Codex", "ollama": "Ollama", "lmstudio": "LM Studio"}


def check_ai(result: Optional[dict]) -> dict:
    """``result`` is a router test answer ({success, provider, latency_ms, error_code}) or None (skipped)."""
    t = ("AI brain answers", "Bộ não AI trả lời")
    if result is None:
        return row("ai", SKIP, t, ("Not tested this time.", "Lần này chưa thử."))
    who = _AI_NAMES.get(result.get("provider") or "", result.get("provider") or "AI")
    if result.get("success"):
        ms = int(result.get("latency_ms") or 0)
        return row("ai", OK, t, (f"{who} said hi in {ms} ms.", f"{who} chào lại sau {ms} ms."))
    code = result.get("error_code") or "error"
    if code == "timeout":
        return row("ai", WARN, t, (f"{who} took too long to answer. Try again in a minute.",
                                   f"{who} trả lời quá lâu. Thử lại sau một phút."), AI_FIX)
    words = {
        "not_installed": ("No AI is installed or picked yet.", "Chưa cài hoặc chưa chọn AI nào."),
        "not_signed_in": (f"{who} needs you to sign in once.", f"{who} cần đăng nhập một lần."),
        "not_running": (f"{who} isn't running.", f"{who} chưa chạy."),
        "no_model": (f"{who} has no model yet.", f"{who} chưa có mô hình."),
        "needs_key": (f"{who} needs an API key.", f"{who} cần khóa API."),
    }.get(code, (f"{who} didn't answer ({code}).", f"{who} không trả lời ({code})."))
    return row("ai", FAIL, t, words, AI_FIX)


def check_permission(id: str, allowed: Optional[bool], optional: bool = False) -> dict:
    names = {
        "screen_recording": (("Screen Recording", "Ghi màn hình"), "Privacy_ScreenCapture",
                             ("so BroBuddy can see what you see", "để BroBuddy nhìn thấy màn hình")),
        "accessibility": (("Accessibility", "Trợ năng"), "Privacy_Accessibility",
                          ("so BroBuddy can click and type for you", "để BroBuddy bấm và gõ giúp bạn")),
        "input_monitoring": (("Input Monitoring", "Theo dõi đầu vào"), "Privacy_ListenEvent",
                             ("so a walkthrough notices your clicks sooner (optional)",
                              "để hướng dẫn nhận ra cú bấm của bạn nhanh hơn (tùy chọn)")),
    }
    title, pane, why = names[id]
    if allowed is None:
        return row(id, SKIP, title, ("Couldn't check right now (the server checks this).", "Chưa kiểm tra được lúc này (máy chủ kiểm tra mục này)."))
    if allowed:
        return row(id, OK, title, ("Allowed.", "Đã cho phép."))
    return row(id, WARN if optional else FAIL, title, (f"Off: turn it on {why[0]}.", f"Đang tắt: bật lên {why[1]}."),
               fix("open_pane", "Open System Settings", "Mở Cài đặt hệ thống", PANE + pane))


VOICE_FIX = fix("download_voice", "Download voice model", "Tải mô hình giọng nói")


def check_voice_model(present: bool, sha_ok: Optional[bool]) -> dict:
    t = ("Voice model", "Mô hình giọng nói")
    if not present:
        return row("voice_model", WARN, t, ("Not downloaded yet (492 MB). Typing still works.",
                                            "Chưa tải (492 MB). Gõ chữ vẫn dùng được."), VOICE_FIX)
    if sha_ok is False:
        return row("voice_model", FAIL, t, ("The file is damaged. Download it again.", "Tệp bị hỏng. Tải lại nhé."), VOICE_FIX)
    return row("voice_model", OK, t, ("Downloaded and checked.", "Đã tải và kiểm tra."))


def check_disk(free_bytes: int) -> dict:
    t = ("Disk space", "Dung lượng ổ đĩa")
    gb = free_bytes / GB
    # Vietnamese writes decimals with a comma (124,5 GB).
    detail = (f"{gb:.1f} GB free.", f"Còn trống {gb:.1f} GB.".replace(".", ",", 1))
    storage = fix("open_pane", "Open Storage settings", "Mở cài đặt Dung lượng",
                  "x-apple.systempreferences:com.apple.settings.Storage")
    if gb < 2:
        return row("disk", FAIL, t, (detail[0] + " BroBuddy needs at least 2 GB.", detail[1] + " BroBuddy cần ít nhất 2 GB."), storage)
    if gb < 8:
        return row("disk", WARN, t, (detail[0] + " Getting low.", detail[1] + " Sắp đầy rồi."), storage)
    return row("disk", OK, t, detail)


def check_updates(reachable: bool, signature_ok: Optional[bool], version: Optional[str]) -> dict:
    t = ("Update channel", "Kênh cập nhật")
    if not reachable:
        return row("updates", WARN, t, ("Can't reach the update page. Check your internet.",
                                        "Không mở được trang cập nhật. Kiểm tra mạng nhé."))
    if not signature_ok:
        return row("updates", FAIL, t, ("The update file's signature is wrong, so BroBuddy won't use it.",
                                        "Chữ ký tệp cập nhật sai nên BroBuddy sẽ không dùng."))
    v = version or "?"
    return row("updates", OK, t, (f"Reachable and signed. Latest: {v}.", f"Kết nối được, có chữ ký. Mới nhất: {v}."))


def check_clock(skew_seconds: Optional[float]) -> dict:
    t = ("Clock", "Đồng hồ")
    if skew_seconds is None:
        return row("clock", SKIP, t, ("Couldn't compare with the internet time.", "Chưa so được với giờ trên mạng."))
    s = abs(skew_seconds)
    if s <= 120:
        return row("clock", OK, t, ("On time.", "Đúng giờ."))
    mins = int(round(s / 60))
    return row("clock", WARN if s <= 3600 else FAIL, t,
               (f"About {mins} min off. Reminders and sign-ins can break.", f"Lệch khoảng {mins} phút. Nhắc việc và đăng nhập có thể lỗi."),
               fix("open_pane", "Open Date & Time", "Mở Ngày & Giờ", "x-apple.systempreferences:com.apple.Date-Time-Settings.extension"))


def check_keychain(state: str) -> dict:
    """``state``: found | missing | locked | error | unsupported (metadata lookup, never the secret)."""
    t = ("Keychain", "Chuỗi khóa")
    if state == "found":
        return row("keychain", OK, t, ("Reachable without asking.", "Truy cập được, không cần hỏi."))
    if state == "unsupported":
        return row("keychain", SKIP, t, ("Not a Mac.", "Không phải máy Mac."))
    if state == "missing":
        return row("keychain", WARN, t, ("The server's key isn't in the Keychain; the private file copy is used.",
                                         "Khóa máy chủ không có trong Chuỗi khóa; đang dùng bản tệp riêng."),
                   fix("restart_server", "Restart server", "Khởi động lại"))
    return row("keychain", FAIL, t, ("The Keychain is locked or not answering. Unlock your Mac and try again.",
                                     "Chuỗi khóa đang khóa hoặc không trả lời. Mở khóa máy rồi thử lại."))


# ---------------------------------------------------------------- probes (real)

def installed_version(root: Optional[Path] = None) -> Optional[str]:
    """The VERSION file next to this source tree (None in a dev checkout)."""
    base = root or Path(__file__).resolve().parents[3]
    try:
        text = (base / "VERSION").read_text(encoding="utf-8").strip()
    except OSError:
        return None
    return text[:64] or None


RUNNING_VERSION = installed_version()


def whisper_model_path() -> Path:
    """Same rule as voice.transcription (not imported: the voice package pulls in pygame)."""
    from brobuddy_core.branding import env, legacy_support_dir
    override = env("WHISPER_MODEL")
    if override:
        return Path(override)
    rel = Path("whisper") / "whisper-medium-q4_1.bin"
    current, legacy = support_dir() / rel, legacy_support_dir() / rel
    return legacy if not current.is_file() and legacy.is_file() else current


def file_sha_ok(path: Path, expected: str = WHISPER_SHA256, cache: Optional[Path] = None) -> Optional[bool]:
    """Hashes once per (size, mtime); the answer is cached next to the support data."""
    try:
        st = path.stat()
    except OSError:
        return None
    cache = cache or support_dir() / "doctor-hash-cache.json"
    key = f"{path}:{st.st_size}:{int(st.st_mtime)}"
    try:
        saved = json.loads(cache.read_text())
        if saved.get("key") == key:
            return bool(saved.get("ok"))
    except (OSError, ValueError, AttributeError):
        pass
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(8 << 20), b""):
            h.update(chunk)
    ok = h.hexdigest() == expected
    try:
        cache.parent.mkdir(parents=True, exist_ok=True)
        cache.write_text(json.dumps({"key": key, "ok": ok}))
    except OSError:
        pass
    return ok


def keychain_state(items=KEYCHAIN_ITEMS, run=subprocess.run) -> str:
    """Metadata-only lookup (`security find-generic-password` without -w): never decrypts,
    so macOS never shows a password prompt. Output is discarded."""
    if sys.platform != "darwin":
        return "unsupported"
    try:
        for service, account in items:
            r = run(["/usr/bin/security", "find-generic-password", "-s", service, "-a", account],
                    stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=3)
            if r.returncode == 44:
                return "missing"
            if r.returncode != 0:
                return "locked"
        return "found"
    except (OSError, subprocess.TimeoutExpired):
        return "error"


def verify_signature(data: bytes, sig: bytes, openssl: str = "/usr/bin/openssl") -> bool:
    if not os.path.exists(openssl):
        openssl = shutil.which("openssl") or openssl
    with tempfile.TemporaryDirectory() as d:
        paths = [Path(d) / n for n in ("k.pem", "f", "f.sig")]
        for p, b in zip(paths, (UPDATE_PUBKEY.encode(), data, sig)):
            p.write_bytes(b)
        try:
            r = subprocess.run([openssl, "dgst", "-sha256", "-verify", str(paths[0]), "-signature", str(paths[2]), str(paths[1])],
                               capture_output=True, timeout=10)
        except (OSError, subprocess.TimeoutExpired):
            return False
        return r.returncode == 0


def fetch_update(site: str = UPDATE_SITE, timeout: float = 6.0) -> dict:
    """{reachable, signature_ok, version, skew_seconds}. GETs latest.json + .sig from the release site."""
    out: dict[str, Any] = {"reachable": False, "signature_ok": None, "version": None, "skew_seconds": None}
    try:
        with urllib.request.urlopen(urllib.request.Request(f"{site}/latest.json", headers={"Cache-Control": "no-cache"}),
                                    timeout=timeout) as r:
            body = r.read(65536)
            date = r.headers.get("Date")
        with urllib.request.urlopen(f"{site}/latest.json.sig", timeout=timeout) as r:
            sig = r.read(4096)
    except Exception:
        return out
    out["reachable"] = True
    if date:
        try:
            out["skew_seconds"] = time.time() - parsedate_to_datetime(date).timestamp()
        except (TypeError, ValueError):
            pass
    out["signature_ok"] = verify_signature(body, sig)
    if out["signature_ok"]:
        try:
            out["version"] = str(json.loads(body).get("version"))[:64]
        except (ValueError, AttributeError):
            pass
    return out


def _permissions() -> dict:
    from brobuddy_core import macos_permissions as m
    return {"screen_recording": m.screen_recording_allowed(), "accessibility": m.accessibility_trusted(),
            "input_monitoring": m.input_monitoring_allowed()}


@dataclass
class Probes:
    """Every outside fact the checks need. Tests replace any field with a fake."""
    server_up: Callable[[], bool] = lambda: True
    running_version: Callable[[], Optional[str]] = lambda: RUNNING_VERSION
    installed_version: Callable[[], Optional[str]] = installed_version
    host: Callable[[], str] = lambda: "127.0.0.1"
    ai_test: Optional[Callable[[], Awaitable[dict]]] = None
    permissions: Callable[[], dict] = _permissions
    voice: Callable[[], tuple[bool, Optional[bool]]] = field(default=lambda: _voice())
    disk_free: Callable[[], int] = lambda: shutil.disk_usage(str(Path.home())).free
    update: Callable[[], dict] = fetch_update
    keychain: Callable[[], str] = keychain_state


def _voice() -> tuple[bool, Optional[bool]]:
    p = whisper_model_path()
    return (p.is_file(), file_sha_ok(p) if p.is_file() else None)


AI_TIMEOUT = 25.0


async def run(probes: Probes, app_version: Optional[str] = None, network: bool = True) -> dict:
    """All checks, worst first. Blocking probes run in threads, side by side."""
    async def thread(fn, *a):
        try:
            return await asyncio.to_thread(fn, *a)
        except Exception:
            return None

    async def ai():
        if probes.ai_test is None:
            return None
        try:
            return await asyncio.wait_for(probes.ai_test(), AI_TIMEOUT)
        except asyncio.TimeoutError:
            return {"success": False, "error_code": "timeout"}
        except Exception:
            return {"success": False, "error_code": "error"}

    up, perms, voice, free, upd, kc, ai_result = await asyncio.gather(
        thread(probes.server_up), thread(probes.permissions), thread(probes.voice), thread(probes.disk_free),
        thread(probes.update) if network else asyncio.sleep(0, None), thread(probes.keychain), ai())
    perms = perms or {}
    upd = upd or {"reachable": False}
    checks = [
        check_server(bool(up), probes.running_version(), probes.installed_version(), app_version),
        check_loopback(probes.host()),
        check_ai(ai_result),
        check_permission("screen_recording", perms.get("screen_recording")),
        check_permission("accessibility", perms.get("accessibility")),
        check_permission("input_monitoring", perms.get("input_monitoring"), optional=True),
        check_voice_model(*(voice or (False, None))),
        check_disk(free if isinstance(free, int) else 0),
        check_updates(upd.get("reachable", False), upd.get("signature_ok"), upd.get("version"))
        if network else row("updates", SKIP, ("Update channel", "Kênh cập nhật"), ("Skipped (offline check).", "Bỏ qua (kiểm tra ngoại tuyến).")),
        check_clock(upd.get("skew_seconds")),
        check_keychain(kc or "error"),
    ]
    return report(checks)


def report(checks: list[dict]) -> dict:
    from brobuddy_core.support_bundle import redact_support
    checks = redact_support(sorted(checks, key=lambda c: ORDER.get(c["status"], 9)))
    counts = {s: sum(c["status"] == s for c in checks) for s in (OK, WARN, FAIL, SKIP)}
    overall = FAIL if counts[FAIL] else WARN if counts[WARN] else OK
    return {"overall": overall, "counts": counts, "checks": checks, "generated_at": int(time.time())}


# ---------------------------------------------------------------- terminal

def _token() -> Optional[str]:
    for d in (data_dir(), legacy_data_dir()):
        try:
            t = (d / "server_token").read_text().strip()
            if t:
                return t
        except OSError:
            continue
    return None


def ask_server(port: int, no_ai: bool, timeout: float = 45.0) -> Optional[dict]:
    """GET /api/doctor from the local server; the token goes in a header, never argv."""
    token = _token()
    if not token:
        return None
    url = f"http://127.0.0.1:{port}/api/doctor" + ("?ai=0" if no_ai else "")
    req = urllib.request.Request(url, headers={"Authorization": f"Bearer {token}"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            data = json.loads(r.read(1 << 20))
        return data if isinstance(data, dict) and isinstance(data.get("checks"), list) else None
    except Exception:
        return None


def _port_open(port: int) -> bool:
    import socket
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=1):
            return True
    except OSError:
        return False


SYMBOL = {OK: ("✓", "32"), WARN: ("!", "33"), FAIL: ("✗", "31"), SKIP: ("–", "90")}


def render(result: dict, vi: bool = False, color: bool = False) -> str:
    lines = ["BroBuddy · " + ("Kiểm tra thiết lập" if vi else "Check my setup"), ""]
    for c in result["checks"]:
        sym, code = SYMBOL.get(c["status"], ("?", "0"))
        mark = f"\033[{code}m{sym}\033[0m" if color else sym
        title, detail = (c["title_vi"], c["detail_vi"]) if vi else (c["title"], c["detail"])
        lines.append(f" {mark} {title:<22} {detail}")
        if c.get("fix") and c["status"] in (WARN, FAIL):
            f = c["fix"]
            lines.append(f"   {'→ ' + (f['label_vi'] if vi else f['label'])}" + (f"  ({f['url']})" if f.get("url") else ""))
    n = result["counts"]
    lines += ["", (f"{n[OK]} ổn · {n[WARN]} cần xem · {n[FAIL]} lỗi" if vi else f"{n[OK]} ok · {n[WARN]} to look at · {n[FAIL]} broken")]
    if result.get("source") == "local":
        lines.append("(Máy chủ chưa chạy: chỉ kiểm tra được một phần.)" if vi else "(Server is down: only some checks could run.)")
    return "\n".join(lines)


def main(argv: Optional[list[str]] = None) -> int:
    import argparse
    p = argparse.ArgumentParser(prog="brobuddy doctor", description="Check my setup")
    p.add_argument("--json", action="store_true", help="machine-readable output")
    p.add_argument("--no-ai", action="store_true", help="skip the tiny AI test")
    p.add_argument("--offline", action="store_true", help="skip the update-page check")
    p.add_argument("--vi", action="store_true", help="Vietnamese")
    a = p.parse_args(argv)
    port = int(os.environ.get("BROBUDDY_DOCTOR_PORT") or os.environ.get("BROBUDDY_SERVER_PORT") or 20129)
    result = ask_server(port, a.no_ai) if _port_open(port) else None
    if result is not None:
        result["source"] = "server"
    else:
        up = _port_open(port)
        probes = Probes(server_up=lambda: up, running_version=lambda: None,
                        host=lambda: "127.0.0.1", permissions=lambda: {})
        result = asyncio.run(run(probes, network=not a.offline))
        result["source"] = "local"
    if a.json:
        print(json.dumps(result, ensure_ascii=False, indent=2))
    else:
        print(render(result, vi=a.vi, color=sys.stdout.isatty()))
    return 1 if result.get("overall") == FAIL else 0


if __name__ == "__main__":
    raise SystemExit(main())
