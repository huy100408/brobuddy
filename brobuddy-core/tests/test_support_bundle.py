"""Support bundle: redaction of every secret shape we know (big fixture), home paths, contents and zip."""
from __future__ import annotations

import io
import json
import zipfile

from brobuddy_core import support_bundle as sb

HOME = "/Users/kiddo"
SERVER_TOKEN = "Qx7_aZ" + "k" * 37  # secrets.token_urlsafe(32): 43 url-safe chars
SECRETS = {
    "anthropic": "sk-ant-api03-" + "A1b2C3d4" * 6,
    "openai": "sk-proj-" + "Zz9Yy8Xx" * 5,
    "openai_plain": "sk-" + "a" * 48,
    "fish": "0123456789abcdef0123456789abcdef",
    "google": "AIza" + "B" * 35,
    "github": "ghp_" + "c" * 36,
    "jwt": "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.abcdefghijklmnop",
    "bridge": "jv_" + "d" * 40,
    "server": SERVER_TOKEN,
    "pem": "-----BEGIN RSA PRIVATE KEY-----\nMIIEow\n-----END RSA PRIVATE KEY-----",
    "email": "brian.nguyen+kid@example.com",
    "stripe": "sk_live_" + "e" * 24,
    "slack": "xoxb-1234567890-abcdefghij",
    "aws": "AKIA" + "F" * 16,
}

LOG = "\n".join([
    f"2026-12-18 INFO loaded claude key {SECRETS['anthropic']}",
    f"POST /v1/chat Authorization: Bearer {SECRETS['openai']}",
    f"fish_api_key={SECRETS['fish']} voice ok",
    f'{{"token": "{SECRETS["server"]}", "user": "{SECRETS["email"]}"}}',
    f"X-BroBuddy-Token: {SECRETS['server']}",
    f"google {SECRETS['google']} gh {SECRETS['github']} jwt {SECRETS['jwt']}",
    f"bridge {SECRETS['bridge']} stripe {SECRETS['stripe']} slack {SECRETS['slack']} aws {SECRETS['aws']}",
    f"plain {SECRETS['openai_plain']}",
    SECRETS["pem"],
    f"model at {HOME}/Library/Application Support/BroBuddy/whisper/whisper-medium-q4_1.bin",
    "other user /Users/someone-else/Desktop/file.txt",
    "password: hunter2hunter2",
    "kept: provider=claude_cli latency_ms=812 version 2026.12.17.1151-1176342f",
] * 200)  # 2600 lines


def leaks(text: str) -> list[str]:
    found = [k for k, v in SECRETS.items() if v.split("\n")[0] in text or v in text]
    for bad in ("kiddo", "someone-else", "hunter2", "MIIEow"):
        if bad in text:
            found.append(bad)
    return found


def test_redact_string_big_fixture():
    out = sb.redact_string(LOG, known=[SERVER_TOKEN], home=HOME)
    assert leaks(out) == []
    assert "~/Library/Application Support/BroBuddy" in out and "/Users/<user>/Desktop" in out
    assert "provider=claude_cli latency_ms=812 version 2026.12.17.1151-1176342f" in out


def test_redact_support_structures():
    settings = {"fish_api_key": SECRETS["fish"], "auth_token": SERVER_TOKEN, "nested": [{"note": SECRETS["anthropic"]}],
                "owner_email": SECRETS["email"], "path": f"{HOME}/Documents/BroBuddy", "model": "claude-sonnet"}
    out = sb.redact_support(settings, known=[SERVER_TOKEN], home=HOME)
    text = json.dumps(out)
    assert leaks(text) == [] and out["model"] == "claude-sonnet" and out["path"] == "~/Documents/BroBuddy"


def test_scrub_home_only_prefix():
    assert sb.scrub_home(f"{HOME}/a and {HOME}", HOME) == "~/a and ~"
    assert sb.scrub_home("/Users/<user>", HOME) == "/Users/<user>"


def _home(tmp_path):
    home = tmp_path / "kiddo"
    (home / "Library/Application Support/BroBuddy/server").mkdir(parents=True)
    (home / "Library/Application Support/BroBuddy/server/server.stderr.log").write_text(LOG.replace(HOME, str(home)))
    crash = home / "Library/Logs/DiagnosticReports"
    crash.mkdir(parents=True)
    (crash / "BroBuddyApp-2026-12-13-163112.ips").write_text(f"crash at {home}/x token={SERVER_TOKEN}")
    (crash / "Safari-2026-12-13.ips").write_text("not ours")
    return home


def test_build_preview_zip(tmp_path):
    home = _home(tmp_path)
    logs = []

    def log_runner(argv, **kw):
        logs.append(argv)

        class R:
            returncode, stdout = 0, "\n".join(f"app line {i} {SECRETS['email']}" for i in range(3000))
        return R()

    doctor = {"overall": "warn", "checks": [{"id": "ai", "status": "warn", "title": "AI", "detail": f"key {SECRETS['openai']}"}]}
    files = sb.build(doctor, {"app": "v1"}, {"server": {"fish_api_key": SECRETS["fish"]}}, known=[SERVER_TOKEN],
                     home=home, log_runner=log_runner)
    names = set(files)
    assert {"README.txt", "doctor.json", "versions.json", "settings.json", "crash-reports.txt", "logs/server.stderr.log"} <= names
    assert not any(n.startswith("crashes/") for n in names)  # names only unless ticked
    assert files["crash-reports.txt"].decode() == "BroBuddyApp-2026-12-13-163112.ips"
    assert files["logs/server.stderr.log"].decode().count("\n") <= sb.LOG_LINES
    if "logs/app.log" in files:  # darwin only
        assert files["logs/app.log"].decode().count("\n") == sb.LOG_LINES - 1
        assert "subsystem" in logs[0][-1]
    for name, data in files.items():
        assert leaks(data.decode().replace(str(home), HOME)) == [], name
        assert str(home) not in data.decode(), name
    rows = sb.preview(files)
    assert all(r["about"] and r["about_vi"] for r in rows)
    with zipfile.ZipFile(io.BytesIO(sb.to_zip(files))) as z:
        assert sorted(z.namelist()) == sorted(f"brobuddy-support/{n}" for n in files)


def test_crash_contents_when_ticked(tmp_path):
    home = _home(tmp_path)
    class Failed:
        returncode, stdout = 1, ""
    files = sb.build({}, {}, {}, crash_contents=True, known=[SERVER_TOKEN], home=home, log_runner=lambda *a, **k: Failed())
    assert "logs/app.log" not in files
    body = files["crashes/BroBuddyApp-2026-12-13-163112.ips"].decode()
    assert "crash at ~/x" in body and SERVER_TOKEN not in body
    assert "Safari" not in "".join(files)


def test_summary_text():
    text = sb.summary({"checks": [{"status": "ok", "title": "Disk", "detail": "50 GB"}]}, {"app": "v1"})
    assert "app: v1" in text and "[ok] Disk: 50 GB" in text
