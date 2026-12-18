"""Local Whisper model catalog and the one rule that picks the file (shared by app and server).

The Mac app writes the user's pick to ``<support>/whisper/model.json`` (``{"model": "turbo"}``);
the server reads it on every transcription so both always use the same model. Swift twin:
``WhisperModelChoice`` in BroBuddyApp/Services/WhisperEngine.swift (test_whisper_models checks parity).
Kept outside the ``voice`` package so the doctor can import it without pygame.
"""
from __future__ import annotations

import json
from dataclasses import dataclass
from pathlib import Path
from typing import Optional

from brobuddy_core.branding import env, legacy_support_dir, support_dir

_HF = "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/"


@dataclass(frozen=True)
class WhisperModel:
    id: str
    file: str
    url: str
    sha256: str
    bytes: int


MODELS = {
    m.id: m
    for m in (
        WhisperModel("turbo", "ggml-large-v3-turbo-q5_0.bin", _HF + "ggml-large-v3-turbo-q5_0.bin",
                     "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2", 574_041_195),
        WhisperModel("medium", "whisper-medium-q4_1.bin", "https://blob.handy.computer/whisper-medium-q4_1.bin",
                     "79283fc1f9fe12ca3248543fbd54b73292164d8df5a16e095e2bceeaaabddf57", 491_852_915),
        WhisperModel("small", "ggml-small-q5_1.bin", _HF + "ggml-small-q5_1.bin",
                     "ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb", 190_085_487),
    )
}
DEFAULT = "turbo"  # benchmark winner (scripts/bench_stt.py); new installs get it
LEGACY = "medium"  # existing installs keep it until the user picks

# Vocabulary hint passed as whisper's initial prompt: app names the user says most.
PROMPTS = {
    "en": "BroBuddy, Safari, Finder, TextEdit, Calculator, Notes, YouTube, Zalo, Messenger.",
    "vi": "BroBuddy, Safari, Finder, YouTube, Zalo, Messenger. Mở, nhắc tôi, ghi chú, máy tính.",
}


def model_file(model_id: str, base: Optional[Path] = None) -> Path:
    """Where a model lives; the medium file may still sit in the pre-rename folder."""
    rel = Path("whisper") / MODELS[model_id].file
    current = (base or support_dir()) / rel
    if base is None:
        legacy = legacy_support_dir() / rel
        if not current.is_file() and legacy.is_file():
            return legacy
    return current


def selected_id(base: Optional[Path] = None) -> str:
    """The user's pick; with none saved, an existing medium download wins over a new download."""
    try:
        picked = json.loads(((base or support_dir()) / "whisper" / "model.json").read_text()).get("model")
    except (OSError, ValueError, AttributeError):
        picked = None
    if picked in MODELS:
        return picked
    return LEGACY if model_file(LEGACY, base).is_file() else DEFAULT


def active(base: Optional[Path] = None) -> tuple[str, Path]:
    """(model id, file) to load: the pick, else the installed medium while the pick downloads."""
    override = env("WHISPER_MODEL")
    if override:
        return "custom", Path(override)
    chosen = selected_id(base)
    path = model_file(chosen, base)
    if not path.is_file():
        for other in (LEGACY, *MODELS):
            if model_file(other, base).is_file():
                return other, model_file(other, base)
    return chosen, path
