"""Saved walkthroughs: portable, redacted, capped recipes kept next to macros (data_dir/walkthroughs).

A recipe holds only the app bundle id, short step instructions and control descriptors (role, label,
AX path). Never typed text, field values or sensitive controls. Replay re-finds each control via
accessibility; a recipe that misses on two replays is retired (deleted).
"""
from __future__ import annotations

import json
import os
import re
import secrets
import time
from pathlib import Path
from typing import Any, Dict, List, Optional

from brobuddy_core.security import sensitive as _sensitive
from brobuddy_core.security.secrets import redact_text

VERSION = 1
MAX_STEPS = 12
MAX_TEXT = 200
MAX_RECIPES = 200
RETIRE_AFTER = 2
_ID = re.compile(r"^wt-[a-z0-9-]{1,40}-[0-9a-f]{4}$")


def _text(value: Any, limit: int = MAX_TEXT) -> str:
    text = "".join(c for c in str(value or "") if c.isprintable())
    text = redact_text(text)
    if _sensitive.looks_like_secret_value(text):
        return ""
    return text[:limit].strip()


def _descriptor(control: Any) -> Optional[Dict[str, str]]:
    if not isinstance(control, dict):
        return None
    role, label = _text(control.get("role"), 40), _text(control.get("label"), 120)
    if not role or not label or _sensitive.is_sensitive_text(label) or _sensitive.is_secure_role(role):
        return None
    path = str(control.get("path") or "")
    return {"role": role, "label": label,
            "path": path if len(path) <= 400 and re.fullmatch(r"(AXWindow|AXMenuBar)(/\d{1,4})*", path) else ""}


def build(walk: Dict[str, Any], name: str = "") -> Dict[str, Any]:
    """A recipe from a finished walkthrough record {goal, app, bundle_id, steps:[{instruction, control}]}."""
    steps = []
    for step in list(walk.get("steps") or [])[:MAX_STEPS]:
        instruction = _text(step.get("instruction"))
        if instruction:
            steps.append({"instruction": instruction, "control": _descriptor(step.get("control"))})
    if not steps:
        raise ValueError("Nothing to keep from this walkthrough")
    goal = _text(walk.get("goal"))
    name = _text(name, 60) or goal[:60] or "Walkthrough"
    slug = re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")[:40] or "steps"
    return {"version": VERSION, "id": f"wt-{slug}-{secrets.token_hex(2)}", "name": name, "goal": goal,
            "app_bundle_id": _text(walk.get("bundle_id"), 120), "app": _text(walk.get("app"), 60),
            "created_at": time.time(), "misses": 0, "steps": steps}


class RecipeStore:
    def __init__(self, root: Optional[Path] = None) -> None:
        self._root = root

    @property
    def root(self) -> Path:
        if self._root is None:
            from brobuddy_core.macros.packs import directory
            self._root = directory("walkthroughs")
        self._root.mkdir(mode=0o700, parents=True, exist_ok=True)
        return self._root

    def _path(self, recipe_id: str) -> Path:
        if not isinstance(recipe_id, str) or not _ID.match(recipe_id):
            raise FileNotFoundError(recipe_id)
        return self.root / f"{recipe_id}.json"

    def save(self, recipe: Dict[str, Any]) -> Dict[str, Any]:
        if len(list(self.root.glob("wt-*.json"))) >= MAX_RECIPES:
            raise ValueError("Too many saved walkthroughs; delete some first")
        self._write(recipe, exclusive=True)
        return summary(recipe)

    def _write(self, recipe: Dict[str, Any], exclusive: bool = False) -> None:
        path = self._path(recipe["id"])
        tmp = path.with_suffix(".tmp")
        flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC
        if exclusive and path.exists():
            raise FileExistsError(recipe["id"])
        with os.fdopen(os.open(tmp, flags, 0o600), "w", encoding="utf-8") as out:
            json.dump(recipe, out, ensure_ascii=False)
        os.replace(tmp, path)

    def load(self, recipe_id: str) -> Dict[str, Any]:
        data = json.loads(self._path(recipe_id).read_text(encoding="utf-8"))
        if not isinstance(data, dict) or data.get("version") != VERSION or not isinstance(data.get("steps"), list):
            raise FileNotFoundError(recipe_id)
        return data

    def list(self) -> List[Dict[str, Any]]:
        items = []
        for path in sorted(self.root.glob("wt-*.json")):
            try:
                items.append(summary(self.load(path.stem)))
            except (OSError, ValueError):
                continue
        return sorted(items, key=lambda r: -r["created_at"])

    def delete(self, recipe_id: str) -> bool:
        path = self._path(recipe_id)
        if not path.exists():
            raise FileNotFoundError(recipe_id)
        path.unlink()
        return True

    def record_miss(self, recipe_id: str) -> bool:
        """Count one replay that needed the model; True when the recipe was retired (deleted)."""
        try:
            recipe = self.load(recipe_id)
        except (OSError, ValueError):
            return False
        recipe["misses"] = int(recipe.get("misses") or 0) + 1
        if recipe["misses"] >= RETIRE_AFTER:
            return self.delete(recipe_id)
        self._write(recipe)
        return False


def summary(recipe: Dict[str, Any]) -> Dict[str, Any]:
    return {"id": recipe["id"], "name": recipe.get("name", ""), "goal": recipe.get("goal", ""),
            "app_bundle_id": recipe.get("app_bundle_id", ""), "app": recipe.get("app", ""),
            "steps": len(recipe.get("steps") or []), "misses": int(recipe.get("misses") or 0),
            "created_at": float(recipe.get("created_at") or 0)}
