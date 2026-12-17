"""Sensitive-path detection shared by the policy, the shell analyzer and the file walkers.

Every candidate path is expanded (``~``, ``~user``, ``$HOME``, ``${HOME}``) and checked both
as written (normalized) and after ``os.path.realpath`` so symlinks and ``..`` cannot hide a
credential store. Matching is by path prefix, case-insensitive (APFS is case-insensitive by
default), against the current user's home and, for dot-folders, against any home folder.
"""

from __future__ import annotations

import functools
import os
import re
from typing import Any, Iterable, Iterator, List, Optional

# Relative to a home folder. A path is sensitive when it is (or is inside) one of these.
SENSITIVE_HOME_PATHS = (
    ".ssh", ".aws", ".gnupg", ".netrc", ".config/gh", ".npmrc", ".docker/config.json", ".kube",
    ".password-store", ".pki", ".git-credentials", ".pypirc", ".config/gcloud", ".azure",
    ".brobuddy", ".jarvis", ".config/brobuddy",
    "Library/Keychains", "Library/Cookies", "Library/Safari", "Library/Messages", "Library/Mail",
    "Library/Containers/com.apple.Safari", "Library/Containers/com.apple.mail",
    "Library/Application Support/BroBuddy", "Library/Application Support/JARVIS",
    "Library/Application Support/Google/Chrome", "Library/Application Support/Firefox",
    "Library/Application Support/Arc", "Library/Application Support/BraveSoftware",
    "Library/Application Support/Microsoft Edge", "Library/Application Support/com.operasoftware.Opera",
    "Library/LaunchAgents",
)
# Absolute system paths (both the /etc symlink and its /private target on macOS).
SENSITIVE_ABSOLUTE_PATHS = (
    "/Library/Keychains", "/System/Library/Keychains", "/Library/LaunchAgents", "/Library/LaunchDaemons",
    "/etc/sudoers", "/etc/sudoers.d", "/etc/master.passwd", "/etc/shadow", "/etc/pam.d",
    "/private/etc/sudoers", "/private/etc/sudoers.d", "/private/etc/master.passwd", "/private/etc/pam.d",
    "/var/db/sudo", "/private/var/db/sudo", "/var/root", "/private/var/root",
)

# Legacy name patterns (kept: anything they flagged before stays flagged).
SENSITIVE_NAME_PATTERNS: List[re.Pattern] = [
    re.compile(r"\.env(\.[a-zA-Z0-9]+)?$", re.IGNORECASE),
    re.compile(r"\b(id_rsa|id_ed25519|id_ecdsa|id_dsa)(\.pub)?$", re.IGNORECASE),
    re.compile(r"\b(credentials|service_account|client_secret)\.json$", re.IGNORECASE),
    re.compile(r"\.aws/(credentials|config)$", re.IGNORECASE),
    re.compile(r"\.ssh/(authorized_keys|config)$", re.IGNORECASE),
    re.compile(r"(\.gnupg|\.pki|\.password-store)\b", re.IGNORECASE),
    re.compile(r"\bkeychain\b", re.IGNORECASE),
    re.compile(r"^/etc/(passwd|shadow|sudoers|pam\.d)", re.IGNORECASE),
    re.compile(r"\.(pem|p12|pfx|keychain-db)$", re.IGNORECASE),
]

# Argument names that carry a filesystem path.
PATH_KEYS = frozenset({
    "path", "paths", "directory", "directories", "dir", "cwd", "target", "file_path", "filepath",
    "file", "files", "filename", "src", "dst", "source", "destination", "dest", "folder", "root",
    "pattern", "file_glob", "glob", "location", "output", "input", "log_path", "workdir",
})
# Free-text arguments: never treated as paths (commands/scripts/prompts are analyzed elsewhere).
NON_PATH_KEYS = frozenset({
    "content", "new_string", "old_string", "text", "command", "script", "prompt", "query", "url",
    "actions", "regex", "message", "body", "title", "label", "description", "category",
    "id_or_query", "question", "summary",
})
_PATHISH = re.compile(r"^(~|/|\$HOME\b|\$\{HOME\}|file://)")
_GLOB = re.compile(r"[*?\[{]")


def home() -> str:
    return os.path.expanduser("~")


def expand(raw: str, cwd: Optional[str] = None) -> str:
    """Expand ~, ~user, $HOME, ${HOME} and make absolute against cwd (no symlink resolution)."""
    text = str(raw).strip()
    if text.lower().startswith("file://"):
        text = text[7:]
    text = re.sub(r"\$\{HOME\}|\$HOME\b", lambda _: home(), text)
    text = os.path.expanduser(text)
    if not os.path.isabs(text):
        text = os.path.join(cwd or os.getcwd(), text)
    return os.path.normpath(text)


def _roots() -> List[str]:
    return _roots_for(home())


@functools.lru_cache(maxsize=8)
def _roots_for(h: str) -> List[str]:
    roots = [os.path.join(h, rel) for rel in SENSITIVE_HOME_PATHS] + list(SENSITIVE_ABSOLUTE_PATHS)
    out = set()
    for r in roots:
        out.add(os.path.normpath(r).casefold())
        try:
            out.add(os.path.realpath(r).casefold())
        except (OSError, ValueError):
            pass
    return sorted(out)


def _under(path: str, roots: Iterable[str]) -> Optional[str]:
    p = path.casefold().rstrip("/") or "/"
    for root in roots:
        if p == root or p.startswith(root.rstrip("/") + "/"):
            return root
    return None


def _any_home_hit(path: str) -> Optional[str]:
    """Dot-folders and Library stores under ANY home (``~otheruser/.ssh``, ``/var/root/.ssh``)."""
    p = "/" + path.casefold().strip("/") + "/"
    for rel in SENSITIVE_HOME_PATHS:
        needle = "/" + rel.casefold() + "/"
        if needle in p:
            return rel
    return None


def sensitive_reason(raw: Any, cwd: Optional[str] = None) -> Optional[str]:
    """Why ``raw`` names a sensitive location, or None. Never raises."""
    if not isinstance(raw, str) or not raw.strip() or "\x00" in raw:
        return None
    try:
        normal = expand(raw, cwd)
    except (ValueError, OSError, KeyError):
        normal = raw
    candidates = [normal]
    try:
        real = os.path.realpath(normal)
        if real != normal:
            candidates.append(real)
    except (OSError, ValueError):
        pass
    roots = _roots()
    h = home().casefold().rstrip("/") + "/"
    for cand in candidates:
        hit = _under(cand, roots) or _any_home_hit(cand)
        if hit:
            shown = "~/" + hit[len(h):] if hit.startswith(h) else hit  # never echo the user's home path
            return f"sensitive location {shown}"
    for cand in [raw.strip()] + candidates:
        for pattern in SENSITIVE_NAME_PATTERNS:
            if pattern.search(cand):
                return f"sensitive file name ({pattern.pattern})"
    return None


def is_sensitive(raw: Any, cwd: Optional[str] = None) -> bool:
    return sensitive_reason(raw, cwd) is not None


def glob_base(value: str) -> str:
    """The literal directory part of a glob pattern ('~/.ssh/*' -> '~/.ssh/'); '' if none."""
    match = _GLOB.search(value)
    if not match:
        return value
    head = value[: match.start()]
    return head if "/" in head or head.startswith("~") else ""


def iter_path_values(args: Any, key: str = "") -> Iterator[str]:
    """Yield every path-like string in a (nested) tool-argument structure."""
    if isinstance(args, dict):
        for k, v in args.items():
            yield from iter_path_values(v, str(k).lower())
    elif isinstance(args, (list, tuple)):
        for v in args:
            yield from iter_path_values(v, key)
    elif isinstance(args, str):
        if key in NON_PATH_KEYS or not args.strip() or "\n" in args:
            return
        if key in PATH_KEYS:
            value = glob_base(args) if key in ("pattern", "file_glob", "glob") else args
            if value.strip():
                yield value
        elif _PATHISH.match(args.strip()):
            yield args


def first_sensitive(args: Any, cwd: Optional[str] = None) -> Optional[tuple]:
    """(value, reason) of the first sensitive path argument, else None."""
    if isinstance(args, dict) and isinstance(args.get("cwd"), str) and args["cwd"].strip():
        cwd = expand(args["cwd"])
    for value in iter_path_values(args):
        reason = sensitive_reason(value, cwd)
        if reason:
            return value, reason
    return None


__all__ = ["SENSITIVE_HOME_PATHS", "SENSITIVE_ABSOLUTE_PATHS", "SENSITIVE_NAME_PATTERNS", "PATH_KEYS",
           "expand", "sensitive_reason", "is_sensitive", "iter_path_values", "first_sensitive", "glob_base"]
