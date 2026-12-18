"""Whisper model pick: catalog, saved choice, medium fallback, prompt, Swift parity."""
import json
import re
from pathlib import Path

import pytest

from brobuddy_core import whisper_models as wm

SWIFT = Path(__file__).resolve().parents[2] / "brobuddy-ios/BroBuddyApp/Services/WhisperEngine.swift"


@pytest.fixture(autouse=True)
def _no_override(monkeypatch, tmp_path):
    monkeypatch.delenv("BROBUDDY_WHISPER_MODEL", raising=False)
    monkeypatch.delenv("JARVIS_WHISPER_MODEL", raising=False)
    monkeypatch.setattr(wm, "legacy_support_dir", lambda: tmp_path / "legacy")


def _touch(base, model_id):
    f = wm.model_file(model_id, base)
    f.parent.mkdir(parents=True, exist_ok=True)
    f.write_bytes(b"x")
    return f


def _pick(base, model_id):
    (base / "whisper").mkdir(parents=True, exist_ok=True)
    (base / "whisper" / "model.json").write_text(json.dumps({"model": model_id}))


def test_new_install_gets_turbo(tmp_path):
    assert wm.selected_id(tmp_path) == "turbo"
    assert wm.active(tmp_path) == ("turbo", tmp_path / "whisper/ggml-large-v3-turbo-q5_0.bin")


def test_existing_medium_user_keeps_medium_until_they_pick(tmp_path):
    medium = _touch(tmp_path, "medium")
    assert wm.active(tmp_path) == ("medium", medium)
    _pick(tmp_path, "turbo")
    assert wm.selected_id(tmp_path) == "turbo"
    assert wm.active(tmp_path) == ("medium", medium)  # turbo not downloaded yet: no silent gap
    turbo = _touch(tmp_path, "turbo")
    assert wm.active(tmp_path) == ("turbo", turbo)


def test_bad_choice_file_is_ignored(tmp_path):
    (tmp_path / "whisper").mkdir()
    (tmp_path / "whisper/model.json").write_text("[1]")
    assert wm.selected_id(tmp_path) == "turbo"
    _pick(tmp_path, "../../etc")
    assert wm.selected_id(tmp_path) == "turbo"


def test_env_override_wins(tmp_path, monkeypatch):
    monkeypatch.setenv("BROBUDDY_WHISPER_MODEL", "/x/y.bin")
    assert wm.active(tmp_path) == ("custom", Path("/x/y.bin"))


def test_catalog_pins_immutable_https_and_sha():
    for m in wm.MODELS.values():
        assert m.url.startswith("https://") and m.url.endswith(m.file)
        assert re.fullmatch(r"[0-9a-f]{64}", m.sha256) and m.bytes > 50_000_000
    assert "/resolve/main/" not in wm.MODELS["turbo"].url


def test_swift_catalog_matches():
    swift = SWIFT.read_text()
    for m in wm.MODELS.values():
        for value in (m.id, m.file, m.url, m.sha256, f"{m.bytes:_}"):
            assert value in swift, (m.id, value)
    assert 'defaultChoice: WhisperModelChoice = .' + wm.DEFAULT in swift
    for prompt in wm.PROMPTS.values():
        assert prompt in swift


def test_decode_params_use_language_prompt():
    from brobuddy_core.voice.transcription import decode_params
    assert decode_params("vi") == {"language": "vi", "initial_prompt": wm.PROMPTS["vi"]}
    assert decode_params("fr")["language"] == "en"
    assert "Safari" in decode_params("en")["initial_prompt"]


def test_server_reloads_when_the_pick_changes(monkeypatch, tmp_path):
    import sys
    import types

    from brobuddy_core.voice import transcription as tr

    loaded = []
    fake = types.ModuleType("pywhispercpp.model")
    fake.Model = lambda path, **kw: loaded.append(path) or object()
    monkeypatch.setitem(sys.modules, "pywhispercpp", types.ModuleType("pywhispercpp"))
    monkeypatch.setitem(sys.modules, "pywhispercpp.model", fake)
    monkeypatch.setattr(tr, "_whisper_model", None)
    a, b = _touch(tmp_path, "medium"), _touch(tmp_path, "turbo")
    current = [a]
    monkeypatch.setattr(tr, "_whisper_model_path", lambda: current[0])
    tr._whisper(); tr._whisper()
    current[0] = b
    tr._whisper()
    assert loaded == [str(a), str(b)]
