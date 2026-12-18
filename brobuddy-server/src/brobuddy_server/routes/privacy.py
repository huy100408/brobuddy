"""The live privacy picture and per-category deletion. Master token only (this Mac's app).

Facts come from the same config and folders the app really uses, so the page cannot drift.
"""
from __future__ import annotations

import os
import shutil
import sqlite3
from pathlib import Path

from fastapi import APIRouter, Depends, HTTPException, Request

from brobuddy_core.branding import data_dir, support_dir
from brobuddy_core.providers import kinds as K
from brobuddy_server.auth import require_master_token

router = APIRouter(prefix="/api/privacy", tags=["privacy"])

KNOWLEDGE_TABLES = ("files", "notes", "tasks", "links")
# Never listed, never deletable here: they hold secrets or the app's own wiring.
NEVER_LEAVES = ("passwords", "keychain", "secure_fields", "api_keys")


def _categories() -> dict[str, dict]:
    """id -> {paths, db}. Built per call so tests and profile changes are respected."""
    data, support = data_dir(), support_dir()
    return {
        "memory": {"paths": [support / "core" / "memory.json", support / "memory.json"]},
        "documents": {"paths": [data / "brobuddy.db"], "db": True},
        "reminders": {"paths": [support / "reminders"]},
        "macros": {"paths": [data / "macros", data / "packs"]},
        "walkthroughs": {"paths": [data / "walkthroughs"]},
        "logs": {"paths": [data / "audit.jsonl", support / "core" / "audit.jsonl", support / "background-tasks"]},
        "voice_cache": {"paths": [support / "voice-cache"]},
    }


def tilde(path: Path) -> str:
    home = str(Path.home())
    text = str(path)
    return "~" + text[len(home):] if text == home or text.startswith(home + os.sep) else text


def _size(path: Path) -> tuple[int, int]:
    """(files, bytes); symlinks count as one tiny entry and are never followed."""
    if path.is_symlink() or path.is_file():
        try:
            return 1, path.lstat().st_size
        except OSError:
            return 0, 0
    files = total = 0
    if path.is_dir():
        for root, _dirs, names in os.walk(path, followlinks=False):
            for name in names:
                try:
                    total += (Path(root) / name).lstat().st_size
                    files += 1
                except OSError:
                    pass
    return files, total


def _knowledge_rows(db: Path) -> int:
    if not db.exists():
        return 0
    try:
        with sqlite3.connect(db, timeout=5) as conn:
            return sum(conn.execute(f"SELECT COUNT(*) FROM {t}").fetchone()[0] for t in KNOWLEDGE_TABLES
                       if conn.execute("SELECT 1 FROM sqlite_master WHERE name=?", (t,)).fetchone())
    except sqlite3.Error:
        return 0


def _describe(cat_id: str, spec: dict) -> dict:
    files = total = 0
    if spec.get("db"):
        files = _knowledge_rows(spec["paths"][0])  # rows, not the shared security db
    else:
        for p in spec["paths"]:
            f, b = _size(p)
            files, total = files + f, total + b
    return {"id": cat_id, "paths": [tilde(p) for p in spec["paths"]], "items": files, "bytes": total,
            "client_side": False}


def _provider(state) -> dict:
    """Who receives screen pictures and questions: the AI the user picked, nothing else."""
    settings = state.provider_settings
    names: list[dict] = []
    try:
        router_cfg = settings.router
        for tier in router_cfg.tiers.values():
            if not tier.enabled or tier.provider in {x["kind"] for x in names}:
                continue
            info = K.KINDS.get(tier.provider)
            names.append({"kind": tier.provider,
                          "label": info.label if info else "Best AI found on this Mac",
                          "local": bool(info and info.kind in K.LOCAL_KINDS)})
    except Exception:
        names = []
    if not names:
        base = settings.public().get("base_url") or ""
        local = "127.0.0.1" in base or "localhost" in base
        names = [{"kind": "custom", "label": base or "Not chosen yet", "local": local}]
    return {"providers": names, "all_local": all(n["local"] for n in names)}


def _voice(state) -> dict:
    pub = state.provider_settings.public()
    engine = str(pub.get("tts_engine") or "kokoro")
    fish = bool(pub.get("fish_api_key_configured"))
    if engine == "fish" and fish:
        when, cloud = "always", True
    elif fish:
        when, cloud = "vietnamese", True  # speech.py: a saved Fish key speaks Vietnamese in the cloud
    else:
        when, cloud = "never", False
    # The Whisper model file decides: present = speech recognition stays on this Mac; absent = the app
    # falls back to Apple's speech recognition, which Apple may process on its servers.
    from brobuddy_core.voice.transcription import _whisper_model_path
    whisper = _whisper_model_path().is_file()
    return {"stt": "local-whisper" if whisper else "apple", "stt_uploaded": False if whisper else None,
            "tts_engine": engine, "tts_cloud": cloud,
            "tts_cloud_when": when, "tts_cloud_name": "Fish Audio" if cloud else None}


@router.get("")
async def privacy(request: Request, _token: str = Depends(require_master_token)):
    state = request.app.state.server_state
    cats = [_describe(i, s) for i, s in _categories().items()]
    cats.insert(0, {"id": "chats", "paths": [], "items": 0, "bytes": 0, "client_side": True})
    return {"provider": _provider(state), "voice": _voice(state),
            "screen": {"only_while_eye_badge_visible": True, "stored": False},
            "categories": cats, "never_leaves": list(NEVER_LEAVES),
            "telemetry": False, "accounts": False}


def _wipe(path: Path) -> tuple[int, int]:
    files, total = _size(path)
    if path.is_symlink() or path.is_file():
        path.unlink(missing_ok=True)
    elif path.is_dir():
        for child in path.iterdir():
            if child.is_symlink() or child.is_file():
                child.unlink(missing_ok=True)
            else:
                shutil.rmtree(child, ignore_errors=True)
    return files, total


def _wipe_knowledge(db: Path) -> int:
    n = _knowledge_rows(db)
    if db.exists():
        with sqlite3.connect(db, timeout=5) as conn:
            for t in KNOWLEDGE_TABLES:
                if conn.execute("SELECT 1 FROM sqlite_master WHERE name=?", (t,)).fetchone():
                    conn.execute(f"DELETE FROM {t}")
    return n


@router.delete("/{category}")
async def delete_category(category: str, confirm: bool = False, _token: str = Depends(require_master_token)):
    spec = _categories().get(category)
    if spec is None:
        raise HTTPException(404, "Unknown category.")
    if not confirm:
        raise HTTPException(422, "Confirm the deletion.")
    if spec.get("db"):
        return {"ok": True, "category": category, "deleted_items": _wipe_knowledge(spec["paths"][0]), "freed_bytes": 0}
    files = total = 0
    for p in spec["paths"]:
        f, b = _wipe(p)
        files, total = files + f, total + b
    return {"ok": True, "category": category, "deleted_items": files, "freed_bytes": total}
