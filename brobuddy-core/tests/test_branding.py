"""BroBuddy names: BROBUDDY_* settings with JARVIS_* fallback, and the one-time data move."""

import os
import stat
from pathlib import Path

from brobuddy_core import branding


def test_env_prefers_new_name_and_falls_back_to_legacy(monkeypatch):
    monkeypatch.delenv("BROBUDDY_MODEL", raising=False)
    monkeypatch.delenv("JARVIS_MODEL", raising=False)
    assert branding.env("MODEL") is None
    assert branding.env("MODEL", "x") == "x"
    monkeypatch.setenv("JARVIS_MODEL", "legacy")
    assert branding.env("MODEL") == "legacy"
    monkeypatch.setenv("BROBUDDY_MODEL", "new")
    assert branding.env("MODEL") == "new"


def test_load_config_reads_both_env_names(monkeypatch, tmp_path):
    from brobuddy_core.config import load_config

    monkeypatch.chdir(tmp_path)
    monkeypatch.setenv("HOME", str(tmp_path))
    for name in ("BROBUDDY_MODEL", "JARVIS_MODEL", "BROBUDDY_CORE_CONFIG", "JARVIS_CORE_CONFIG"):
        monkeypatch.delenv(name, raising=False)
    monkeypatch.setenv("JARVIS_MODEL", "old-model")
    assert load_config().bridge.model == "old-model"
    monkeypatch.setenv("BROBUDDY_MODEL", "new-model")
    assert load_config().bridge.model == "new-model"


def _write(path: Path, data: bytes, mode: int = 0o600) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    os.chmod(path, mode)


def test_migration_copies_legacy_folders_once(tmp_path):
    home = tmp_path
    old = home / ".jarvis"
    _write(old / "server_token", b"tok")
    _write(old / "skills" / "a" / "SKILL.md", b"# a", 0o644)
    _write(old / "big.log", b"0" * (branding.MIGRATION_MAX_FILE_BYTES + 1))
    os.chmod(old, 0o700)
    old_support = home / "Library" / "Application Support" / "JARVIS"
    _write(old_support / "core" / "memory.json", b"{}")

    done = branding.migrate_legacy_data(home)

    new = home / ".brobuddy"
    assert str(new) in done and str(branding.support_dir(home)) in done
    assert (new / "server_token").read_bytes() == b"tok"
    assert stat.S_IMODE((new / "server_token").stat().st_mode) == 0o600
    assert stat.S_IMODE(new.stat().st_mode) == 0o700
    assert (new / "skills" / "a" / "SKILL.md").read_bytes() == b"# a"
    assert not (new / "big.log").exists()  # oversized files stay behind
    assert (branding.support_dir(home) / "core" / "memory.json").read_bytes() == b"{}"
    assert (old / "server_token").read_bytes() == b"tok"  # the old folder is left in place

    # Second run: nothing is copied again, so newer BroBuddy data is never overwritten.
    (new / "server_token").write_bytes(b"newer")
    _write(old / "late.json", b"{}")
    assert branding.migrate_legacy_data(home) == {}
    assert (new / "server_token").read_bytes() == b"newer"
    assert not (new / "late.json").exists()


def test_first_migration_prefers_legacy_files_and_keeps_new_only_files(tmp_path):
    # The launcher may write ~/.brobuddy/server_token before the server's first start.
    _write(tmp_path / ".jarvis" / "pairing.json", b"real")
    _write(tmp_path / ".jarvis" / "sessions.json", b"{}")
    _write(tmp_path / ".brobuddy" / "pairing.json", b"stale")
    _write(tmp_path / ".brobuddy" / "server_token", b"tok")
    branding.migrate_legacy_data(tmp_path)
    assert (tmp_path / ".brobuddy" / "pairing.json").read_bytes() == b"real"
    assert (tmp_path / ".brobuddy" / "sessions.json").read_bytes() == b"{}"
    assert (tmp_path / ".brobuddy" / "server_token").read_bytes() == b"tok"


def test_migration_without_legacy_data_does_nothing(tmp_path):
    assert branding.migrate_legacy_data(tmp_path) == {}
    assert not (tmp_path / ".brobuddy").exists()
