"""Every PyObjC name the code resolves is warmed up front (lazy resolution races across threads)."""
import pathlib
import re

from brobuddy_core.macos_symbols import NAMES

SRC = pathlib.Path(__file__).resolve().parents[1] / "src" / "brobuddy_core"


def used_names():
    used = {m: set() for m in NAMES}
    for path in SRC.rglob("*.py"):
        text = path.read_text(encoding="utf-8")
        for name in re.findall(r"\bQuartz\.([A-Za-z_]\w*)", text):
            used["Quartz"].add(name)
        for module, body in re.findall(r"from (ApplicationServices|AppKit|Quartz) import \(?([^)]*?)\)?\s*(?:#.*)?\n", text):
            for name in re.split(r"[,\s]+", body):
                if re.fullmatch(r"[A-Za-z_]\w*", name or ""):
                    used[module].add(name)
    return used


def test_warm_list_covers_every_used_name():
    for module, names in used_names().items():
        missing = sorted(names - set(NAMES[module]))
        assert not missing, f"add to macos_symbols.NAMES[{module!r}]: {missing}"


def test_screen_watcher_and_snapshot_warm_first():
    for rel in ("screen_watch.py", "guide/controls.py"):
        assert "macos_symbols" in (SRC / rel).read_text(encoding="utf-8"), rel
