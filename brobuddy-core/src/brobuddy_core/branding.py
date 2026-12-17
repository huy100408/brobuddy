"""BroBuddy names, data folders, environment variables, and the one-time move from
the old JARVIS names.

Every module asks this file for its folders and BROBUDDY_* settings, so the legacy
names (``~/.jarvis``, ``Application Support/JARVIS``, ``JARVIS_*``) live only here.
"""

from __future__ import annotations

import os
import shutil
from pathlib import Path
from typing import Optional

APP_NAME = "BroBuddy"
ENV_PREFIX = "BROBUDDY_"

# Read-only fallbacks for installs made before the rename.
LEGACY_ENV_PREFIX = "JARVIS_"
LEGACY_DATA_DIR_NAME = ".jarvis"
LEGACY_SUPPORT_DIR_NAME = "JARVIS"

DATA_DIR_NAME = ".brobuddy"
SUPPORT_DIR_NAME = "BroBuddy"

# Files above this size (model downloads, runaway logs, audio caches) are not copied.
MIGRATION_MAX_FILE_BYTES = 50 * 1024 * 1024
MIGRATION_MARKER = ".migrated-from-jarvis"


def env(name: str, default: Optional[str] = None) -> Optional[str]:
    """BROBUDDY_<name>, else the legacy JARVIS_<name>, else ``default``.

    ``name`` is given without a prefix (``"SERVER_PORT"``). An empty value counts as
    set, matching ``os.environ.get``.
    """
    for key in (ENV_PREFIX + name, LEGACY_ENV_PREFIX + name):
        if key in os.environ:
            return os.environ[key]
    return default


def env_name(name: str) -> str:
    """The new variable name, for messages and child-process environments."""
    return ENV_PREFIX + name


def data_dir(home: Optional[Path] = None) -> Path:
    """``~/.brobuddy``: tokens, sessions, pairing, MCP and skill configuration."""
    return (home or Path.home()) / DATA_DIR_NAME


def support_dir(home: Optional[Path] = None) -> Path:
    """``~/Library/Application Support/BroBuddy``: settings, memory, logs, caches."""
    return (home or Path.home()) / "Library" / "Application Support" / SUPPORT_DIR_NAME


def legacy_data_dir(home: Optional[Path] = None) -> Path:
    return (home or Path.home()) / LEGACY_DATA_DIR_NAME


def legacy_support_dir(home: Optional[Path] = None) -> Path:
    return (home or Path.home()) / "Library" / "Application Support" / LEGACY_SUPPORT_DIR_NAME


def _copy_tree(src: Path, dst: Path) -> int:
    """Copy ``src`` into ``dst``, replacing same-named files; keeps file modes (0600 stays 0600)."""
    copied = 0
    dst.mkdir(parents=True, exist_ok=True)
    try:
        shutil.copymode(src, dst)
    except OSError:
        pass
    for entry in src.iterdir():
        target = dst / entry.name
        try:
            if entry.is_symlink():
                if not target.exists() and not target.is_symlink():
                    target.symlink_to(os.readlink(entry))
                    copied += 1
            elif entry.is_dir():
                copied += _copy_tree(entry, target)
            elif entry.is_file():
                if entry.stat().st_size > MIGRATION_MAX_FILE_BYTES:
                    continue
                shutil.copy2(entry, target)  # copy2 keeps 0600 on token/session files
                copied += 1
        except OSError:
            continue  # one unreadable file must not stop the rest
    return copied


def migrate_legacy_data(home: Optional[Path] = None) -> dict[str, int]:
    """Copy the old JARVIS folders to the BroBuddy ones, once.

    ``~/.jarvis`` -> ``~/.brobuddy`` and ``Application Support/JARVIS`` ->
    ``Application Support/BroBuddy``. The old folders stay in place (an older app
    or a rollback may still read them). Files over 50 MB are skipped; code that
    needs a large legacy file (the Whisper model) looks in the old folder itself.
    Runs once per folder: a marker file in the new folder records the copy. On that
    one run the old files win over same-named files already in the new folder (only
    a launcher-written token or stray test output can be there before the server's
    first start); files only in the new folder are kept. Later runs copy nothing.
    Returns {new folder: files copied} for folders migrated this call.
    """
    done: dict[str, int] = {}
    for old, new in ((legacy_data_dir(home), data_dir(home)),
                     (legacy_support_dir(home), support_dir(home))):
        if not old.is_dir() or (new / MIGRATION_MARKER).exists():
            continue
        try:
            count = _copy_tree(old, new)
            marker = new / MIGRATION_MARKER
            marker.write_text(f"copied from {old}\n", encoding="utf-8")
            os.chmod(marker, 0o600)
        except OSError:
            continue
        done[str(new)] = count
    return done
