"""
Minimal local skills registry: list and load SKILL.md files from one approved directory.
Layout: <skills_dir>/<skill-name>/SKILL.md. Skill text is user-authored local data.
"""

from __future__ import annotations

import os
import re
from pathlib import Path
from typing import Any, Dict, Optional
from brobuddy_core.branding import data_dir, env

MAX_SKILL_BYTES = 64 * 1024
_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$")


def skills_dir() -> Path:
    override = env("SKILLS_DIR")
    return Path(override).expanduser() if override else data_dir() / "skills"


def _resolve_skill(name: str, root: Path) -> Optional[Path]:
    if not _NAME_RE.match(name or ""):
        raise ValueError("Invalid skill name.")
    path = root / name / "SKILL.md"
    if not path.is_file():
        return None
    real = path.resolve()
    if root.resolve() not in real.parents:
        raise ValueError("Skill path escapes the skills directory.")
    return real


def _description(text: str) -> str:
    for line in text.splitlines():
        line = line.strip().lstrip("#").strip()
        if line and line != "---" and not line.startswith("name:"):
            return line.removeprefix("description:").strip()[:200]
    return ""


async def list_skills() -> Dict[str, Any]:
    root = skills_dir()
    skills = []
    if root.is_dir():
        for child in sorted(root.iterdir()):
            try:
                real = _resolve_skill(child.name, root)
            except ValueError:
                continue
            if real:
                with real.open("r", encoding="utf-8", errors="replace") as fh:
                    head = fh.read(2048)
                skills.append({"name": child.name, "description": _description(head)})
    return {"ok": True, "skills": skills, "count": len(skills)}


async def load_skill(name: str) -> Dict[str, Any]:
    try:
        real = _resolve_skill(name, skills_dir())
    except ValueError as exc:
        return {"ok": False, "error": str(exc)}
    if not real:
        return {"ok": False, "error": f"Skill '{name}' not found."}
    with real.open("rb") as fh:
        raw = fh.read(MAX_SKILL_BYTES + 1)
    return {
        "ok": True,
        "name": name,
        "truncated": len(raw) > MAX_SKILL_BYTES,
        "content": raw[:MAX_SKILL_BYTES].decode("utf-8", errors="replace"),
    }


def register_skill_tools(registry) -> None:
    registry.register(
        "list_skills", "List locally installed skills (name and description).",
        {"type": "object", "properties": {}},
    )(list_skills)
    registry.register(
        "load_skill", "Load the SKILL.md instructions of a local skill by name.",
        {"type": "object", "properties": {"name": {"type": "string"}}, "required": ["name"]},
    )(load_skill)
