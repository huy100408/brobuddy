"""
File system read, write, edit, and search tools for BroBuddy Core.
"""

from __future__ import annotations

import asyncio
from functools import wraps
import fnmatch
import os
import re
from pathlib import Path
from typing import Any, Dict, List, Optional


def _background_read(func):
    @wraps(func)
    async def run(*args, **kwargs):
        return await asyncio.to_thread(func, *args, **kwargs)
    return run


def _resolve_path(path_str: str) -> Path:
    return Path(os.path.expanduser(path_str)).resolve()


def _walk(target: Path):
    """os.walk that never descends into protected credential/private-data folders (~/.ssh, keychains,
    browser profiles, ...): a recursive search of ~ must not read them without their own approval."""
    from brobuddy_core.security.paths import is_sensitive

    root_sensitive = is_sensitive(str(target))
    for root, dirs, files in os.walk(target):
        if not root_sensitive:
            dirs[:] = [d for d in dirs if not is_sensitive(os.path.join(root, d))]
            files = [f for f in files if not is_sensitive(os.path.join(root, f))]
        yield root, dirs, files


@_background_read
def read_file(path: str, offset: int = 1, limit: int = 2000) -> Dict[str, Any]:
    """Read lines from a text file on macOS with pagination."""
    target = _resolve_path(path)
    if not target.exists():
        raise FileNotFoundError(f"File not found: {path}")
    if not target.is_file():
        raise IsADirectoryError(f"Path is not a regular file: {path}")

    # Enforce 32MB max limit for safety
    size = target.stat().st_size
    if size > 32 * 1024 * 1024:
        raise ValueError(f"File is too large ({size} bytes). Maximum read size is 32MB.")

    with open(target, "r", encoding="utf-8", errors="replace") as f:
        lines = f.readlines()

    total_lines = len(lines)
    start_idx = max(0, offset - 1)
    end_idx = min(total_lines, start_idx + limit)

    selected_lines = lines[start_idx:end_idx]
    numbered_content = "".join(f"{start_idx + i + 1}\t{line}" for i, line in enumerate(selected_lines))

    return {
        "path": str(target),
        "total_lines": total_lines,
        "offset": offset,
        "limit": limit,
        "content": numbered_content,
    }


async def write_file(path: str, content: str) -> Dict[str, Any]:
    """Write or overwrite a file atomically."""
    target = _resolve_path(path)
    target.parent.mkdir(parents=True, exist_ok=True)

    temp_path = target.with_name(f".tmp_{target.name}_{os.getpid()}")
    try:
        with open(temp_path, "w", encoding="utf-8") as f:
            f.write(content)
            f.flush()
            os.fsync(f.fileno())
        temp_path.replace(target)
    finally:
        if temp_path.exists():
            try:
                temp_path.unlink()
            except OSError:
                pass

    return {"status": "written", "path": str(target), "bytes": len(content.encode("utf-8"))}


async def edit_file(path: str, old_string: str, new_string: str, replace_all: bool = False) -> Dict[str, Any]:
    """Perform exact string replacement inside a file."""
    target = _resolve_path(path)
    if not target.is_file():
        raise FileNotFoundError(f"File not found: {path}")

    with open(target, "r", encoding="utf-8", errors="replace") as f:
        content = f.read()

    if old_string not in content:
        raise ValueError("Target old_string was not found in file.")

    count = content.count(old_string)
    if count > 1 and not replace_all:
        raise ValueError(f"old_string occurs {count} times in file. Use replace_all=True or specify a unique string.")

    if replace_all:
        updated = content.replace(old_string, new_string)
    else:
        updated = content.replace(old_string, new_string, 1)

    await write_file(str(target), updated)
    return {"status": "edited", "path": str(target), "replacements": count if replace_all else 1}


@_background_read
def list_directory(path: str = ".") -> List[Dict[str, Any]]:
    """List entries inside a directory with metadata."""
    target = _resolve_path(path)
    if not target.is_dir():
        raise NotADirectoryError(f"Directory not found: {path}")

    results = []
    for entry in os.scandir(target):
        try:
            stat = entry.stat()
            results.append({
                "name": entry.name,
                "is_dir": entry.is_dir(),
                "size": stat.st_size if entry.is_file() else 0,
                "modified": stat.st_mtime,
            })
        except OSError:
            pass

    return sorted(results, key=lambda e: (not e["is_dir"], e["name"].lower()))


@_background_read
def search_files(directory: str, pattern: str = "*", max_results: int = 50) -> List[str]:
    """Find files matching a glob pattern recursively."""
    target = _resolve_path(directory)
    if not target.is_dir():
        raise NotADirectoryError(f"Directory not found: {directory}")

    matches: List[str] = []
    for root, _, files in _walk(target):
        for filename in fnmatch.filter(files, pattern):
            matches.append(os.path.join(root, filename))
            if len(matches) >= max_results:
                return matches
    return matches


async def delete_file(path: str) -> Dict[str, Any]:
    """Delete a file from disk. Destructive operation; gatekeeper approval required upstream."""
    target = _resolve_path(path)
    if not target.exists():
        raise FileNotFoundError(f"File not found: {path}")
    if target.is_dir():
        raise IsADirectoryError(f"Refusing to delete directory with delete_file: {path}")
    target.unlink()
    return {"status": "deleted", "path": str(target)}


@_background_read
def grep_files(
    directory: str,
    regex: str,
    file_glob: str = "*",
    max_results: int = 50,
) -> List[Dict[str, Any]]:
    """Search for a regular expression pattern inside files."""
    target = _resolve_path(directory)
    if not target.is_dir():
        raise NotADirectoryError(f"Directory not found: {directory}")

    compiled = re.compile(regex)
    matches: List[Dict[str, Any]] = []

    for root, _, files in _walk(target):
        for filename in fnmatch.filter(files, file_glob):
            file_path = Path(root) / filename
            try:
                if file_path.stat().st_size > 5 * 1024 * 1024:
                    continue  # Skip files larger than 5MB
                with open(file_path, "r", encoding="utf-8", errors="ignore") as f:
                    for line_no, line in enumerate(f, start=1):
                        if compiled.search(line):
                            matches.append({
                                "file": str(file_path),
                                "line_number": line_no,
                                "line": line.strip()[:200],
                            })
                            if len(matches) >= max_results:
                                return matches
            except (OSError, UnicodeDecodeError):
                continue
    return matches
