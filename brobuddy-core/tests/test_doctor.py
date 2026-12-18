"""Check my setup: every check in each state, the runner with fakes, terminal rendering, no secrets."""
from __future__ import annotations

import asyncio
import json
import subprocess
from pathlib import Path

import pytest

from brobuddy_core import doctor as d

REPO = Path(__file__).resolve().parents[2]


def ids(rows):
    return {r["id"]: r["status"] for r in rows}


def test_server_states():
    assert d.check_server(False, None, None, None)["status"] == d.FAIL
    assert d.check_server(False, None, None, None)["fix"]["action"] == "restart_server"
    stale = d.check_server(True, "2026.12.01.1000-aaaaaaaa", "2026.12.17.1151-1176342f", None)
    assert stale["status"] == d.WARN and "Restart" in stale["detail"]
    app = d.check_server(True, "2026.12.17.1151-1176342f", "2026.12.17.1151-1176342f", "2026.12.01.1000-aaaaaaaa")
    assert app["status"] == d.WARN and "app" in app["detail"]
    assert d.check_server(True, None, None, "x")["status"] == d.OK  # dev checkout: no VERSION
    assert d.check_server(True, "v1", "v1", "v1")["status"] == d.OK


@pytest.mark.parametrize("host,status", [("127.0.0.1", d.OK), ("localhost", d.OK), ("[::1]", d.OK), ("0.0.0.0", d.WARN)])
def test_loopback(host, status):
    assert d.check_loopback(host)["status"] == status


@pytest.mark.parametrize("result,status", [
    (None, d.SKIP),
    ({"success": True, "provider": "claude_cli", "latency_ms": 812.4}, d.OK),
    ({"success": False, "error_code": "timeout"}, d.WARN),
    ({"success": False, "provider": "codex_cli", "error_code": "not_signed_in"}, d.FAIL),
    ({"success": False, "error_code": "not_installed"}, d.FAIL),
    ({"success": False, "error_code": "weird"}, d.FAIL),
])
def test_ai(result, status):
    r = d.check_ai(result)
    assert r["status"] == status
    if status in (d.WARN, d.FAIL):
        assert r["fix"]["action"] == "open_ai_settings"


def test_numbers_and_names_read_naturally():
    disk = d.check_disk(int(124.5 * d.GB))
    assert disk["detail"] == "124.5 GB free." and disk["detail_vi"] == "Còn trống 124,5 GB."
    hi = d.check_ai({"success": True, "provider": "claude_cli", "latency_ms": 1240})
    assert hi["detail"].startswith("Claude Code said hi") and "claude_cli" not in hi["detail_vi"]


def test_permissions():
    assert d.check_permission("screen_recording", True)["status"] == d.OK
    off = d.check_permission("accessibility", False)
    assert off["status"] == d.FAIL and "Privacy_Accessibility" in off["fix"]["url"]
    assert d.check_permission("input_monitoring", False, optional=True)["status"] == d.WARN
    assert "Privacy_ListenEvent" in d.check_permission("input_monitoring", False, optional=True)["fix"]["url"]
    assert d.check_permission("screen_recording", None)["status"] == d.SKIP


def test_voice_disk_updates_clock_keychain():
    assert d.check_voice_model(False, None)["fix"]["action"] == "download_voice"
    assert d.check_voice_model(True, False)["status"] == d.FAIL
    assert d.check_voice_model(True, True)["status"] == d.OK
    assert d.check_disk(1 * d.GB)["status"] == d.FAIL
    assert d.check_disk(5 * d.GB)["status"] == d.WARN
    assert d.check_disk(50 * d.GB)["status"] == d.OK
    assert d.check_updates(False, None, None)["status"] == d.WARN
    assert d.check_updates(True, False, None)["status"] == d.FAIL
    assert d.check_updates(True, True, "2026.12.17.1151-1176342f")["status"] == d.OK
    assert d.check_clock(None)["status"] == d.SKIP
    assert d.check_clock(30)["status"] == d.OK
    assert d.check_clock(-600)["status"] == d.WARN
    assert d.check_clock(7200)["status"] == d.FAIL
    for state, status in [("found", d.OK), ("missing", d.WARN), ("locked", d.FAIL), ("error", d.FAIL), ("unsupported", d.SKIP)]:
        assert d.check_keychain(state)["status"] == status


def test_every_row_is_bilingual_and_fix_shaped():
    rows = [d.check_server(False, None, None, None), d.check_ai({"success": False, "error_code": "timeout"}),
            d.check_permission("screen_recording", False), d.check_disk(0), d.check_clock(9999), d.check_keychain("missing")]
    for r in rows:
        assert set(r) == {"id", "status", "title", "title_vi", "detail", "detail_vi", "fix"}
        assert r["title_vi"] and r["detail_vi"] and "mình" not in r["detail_vi"]
        assert set(r["fix"]) <= {"action", "label", "label_vi", "url"}


def fakes(**over):
    base = dict(server_up=lambda: True, running_version=lambda: "v1", installed_version=lambda: "v1",
                host=lambda: "127.0.0.1", permissions=lambda: {"screen_recording": True, "accessibility": True,
                                                                "input_monitoring": False},
                voice=lambda: (True, True), disk_free=lambda: 100 * d.GB,
                update=lambda: {"reachable": True, "signature_ok": True, "version": "v2", "skew_seconds": 3.0},
                keychain=lambda: "found")
    base.update(over)
    return d.Probes(**base)


def test_run_all_green_but_optional_input_monitoring():
    async def ai():
        return {"success": True, "provider": "ollama", "latency_ms": 90}
    out = asyncio.run(d.run(fakes(ai_test=ai), app_version="v1"))
    assert len(out["checks"]) == 11
    assert out["overall"] == d.WARN and out["counts"] == {"ok": 10, "warn": 1, "fail": 0, "skip": 0}
    assert out["checks"][0]["id"] == "input_monitoring"  # worst first


def test_run_ai_timeout_and_crashing_probes(monkeypatch):
    monkeypatch.setattr(d, "AI_TIMEOUT", 0.05)

    async def slow():
        await asyncio.sleep(1)

    def boom():
        raise RuntimeError("probe exploded with sk-ant-" + "x" * 30)

    out = asyncio.run(d.run(fakes(ai_test=slow, permissions=boom, keychain=boom, update=boom)))
    s = ids(out["checks"])
    assert s["ai"] == d.WARN and s["screen_recording"] == d.SKIP and s["keychain"] == d.FAIL and s["updates"] == d.WARN
    assert "sk-ant" not in json.dumps(out)


def test_run_offline_skips_network():
    called = []
    out = asyncio.run(d.run(fakes(update=lambda: called.append(1) or {}), network=False))
    assert not called and ids(out["checks"])["updates"] == d.SKIP and ids(out["checks"])["clock"] == d.SKIP


def test_report_scrubs_home_paths(monkeypatch):
    monkeypatch.setenv("HOME", "/Users/kiddo")
    r = d.row("x", d.FAIL, ("t", "t"), ("bad file /Users/kiddo/Library/x.bin", "bad"))
    assert "kiddo" not in json.dumps(d.report([r]))


def test_keychain_lookup_never_reads_the_secret(monkeypatch):
    monkeypatch.setattr(d.sys, "platform", "darwin")
    seen = []

    class R:
        def __init__(self, code):
            self.returncode = code

    def run(argv, **kw):
        seen.append((argv, kw))
        return R(0)

    assert d.keychain_state(run=run) == "found"
    argv, kw = seen[0]
    assert "-w" not in argv and "-g" not in argv and kw["stdout"] == subprocess.DEVNULL and kw["stdin"] == subprocess.DEVNULL
    assert d.keychain_state(run=lambda *a, **k: R(44)) == "missing"
    assert d.keychain_state(run=lambda *a, **k: R(51)) == "locked"

    def hang(*a, **k):
        raise subprocess.TimeoutExpired("security", 3)
    assert d.keychain_state(run=hang) == "error"


def test_update_key_matches_release_key():
    assert d.UPDATE_PUBKEY.strip() == (REPO / "scripts/update-public-key.pem").read_text().strip()


def test_signature_verify_rejects_garbage():
    assert d.verify_signature(b'{"version": "x"}', b"not a signature") is False


def test_sha_cache(tmp_path):
    f = tmp_path / "m.bin"
    f.write_bytes(b"hello")
    cache = tmp_path / "c.json"
    import hashlib
    good = hashlib.sha256(b"hello").hexdigest()
    assert d.file_sha_ok(f, good, cache) is True
    assert json.loads(cache.read_text())["ok"] is True
    assert d.file_sha_ok(f, "0" * 64, cache) is True  # cached by size+mtime, no rehash
    f.write_bytes(b"hello!")
    assert d.file_sha_ok(f, good, cache) is False
    assert d.file_sha_ok(tmp_path / "missing", good, cache) is None


def test_render_and_main(monkeypatch, capsys):
    out = asyncio.run(d.run(fakes(disk_free=lambda: 1 * d.GB)))
    text = d.render(out)
    assert "✗ Disk space" in text and "→ Open Storage settings" in text and "\033[" not in text
    assert "Dung lượng ổ đĩa" in d.render(out, vi=True)
    monkeypatch.setattr(d, "_port_open", lambda port: True)
    monkeypatch.setattr(d, "ask_server", lambda port, no_ai: json.loads(json.dumps(out)))
    assert d.main(["--json"]) == 1
    printed = json.loads(capsys.readouterr().out)
    assert printed["source"] == "server" and printed["overall"] == d.FAIL


def test_ask_server_sends_token_in_header_only(monkeypatch, tmp_path):
    monkeypatch.setenv("HOME", str(tmp_path))
    (tmp_path / ".brobuddy").mkdir()
    (tmp_path / ".brobuddy/server_token").write_text("T" * 43)
    seen = {}

    class Resp:
        def __enter__(self):
            return self

        def __exit__(self, *a):
            return False

        def read(self, n):
            return b'{"checks": [], "overall": "ok"}'

    def fake_open(req, timeout):
        seen["url"], seen["auth"] = req.full_url, req.headers.get("Authorization")
        return Resp()

    monkeypatch.setattr(d.urllib.request, "urlopen", fake_open)
    assert d.ask_server(20129, no_ai=True)["overall"] == "ok"
    assert seen["url"] == "http://127.0.0.1:20129/api/doctor?ai=0" and seen["auth"] == "Bearer " + "T" * 43


def test_whisper_path_matches_transcription(monkeypatch, tmp_path):
    monkeypatch.setenv("HOME", str(tmp_path))
    from brobuddy_core.voice.transcription import _whisper_model_path
    assert d.whisper_model_path() == _whisper_model_path()
