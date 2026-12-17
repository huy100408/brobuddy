"""Finding the official CLIs and local model servers. Read-only, bounded, loopback only.

Sign-in state comes ONLY from the CLI's own status command. We never open token files,
keychain items or the CLIs' config directories.
"""
from __future__ import annotations

import concurrent.futures
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable

from brobuddy_core.provider import is_loopback, validate_base_url
from brobuddy_core.providers import kinds as K

IS_WINDOWS = os.name == "nt"
_VERSION = re.compile(r"\d+\.\d+(?:\.\d+)?(?:[-+.\w]*)")
_LIMIT = 1024 * 1024
_ENV_KEEP = {"PATH", "HOME", "USER", "LOGNAME", "SHELL", "LANG", "LANGUAGE", "TMPDIR", "TEMP", "TMP",
             "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME", "XDG_STATE_HOME", "XDG_RUNTIME_DIR",
             "CLAUDE_CONFIG_DIR", "CODEX_HOME", "SSL_CERT_FILE", "SSL_CERT_DIR", "NODE_EXTRA_CA_CERTS",
             "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY", "ALL_PROXY", "https_proxy", "http_proxy", "no_proxy",
             "SYSTEMROOT", "SystemRoot", "USERPROFILE", "APPDATA", "LOCALAPPDATA", "PROGRAMDATA",
             "PROGRAMFILES", "PROGRAMFILES(X86)", "COMSPEC", "PATHEXT", "WINDIR", "HOMEDRIVE", "HOMEPATH",
             "TERM", "COLORTERM", "NO_COLOR"}
_ENV_KEEP_PREFIXES = ("LC_",)


def home() -> Path:
    return Path(os.path.expanduser("~"))


def extra_bin_dirs() -> list[str]:
    """Common install locations that a GUI app's PATH usually misses."""
    h = home()
    dirs: list[Path] = []
    if IS_WINDOWS:
        for var in ("APPDATA", "LOCALAPPDATA"):
            base = os.environ.get(var)
            if base:
                dirs += [Path(base) / "npm", Path(base) / "Programs" / "claude", Path(base) / "Programs" / "codex",
                         Path(base) / "Programs" / "Ollama", Path(base) / "Programs" / "LM Studio"]
        dirs += [h / ".local" / "bin", h / ".claude" / "local", h / ".lmstudio" / "bin",
                 h / "scoop" / "shims"]
    else:
        dirs += [h / ".local" / "bin", Path("/opt/homebrew/bin"), Path("/usr/local/bin"), h / ".npm-global" / "bin",
                 h / ".claude" / "local", h / ".bun" / "bin", h / ".volta" / "bin", h / ".cargo" / "bin",
                 h / ".lmstudio" / "bin", h / "Library" / "pnpm", h / ".local" / "share" / "pnpm",
                 Path("/Applications/Ollama.app/Contents/Resources")]
        for pattern in (str(h / ".nvm" / "versions" / "node" / "*" / "bin"),
                        str(h / "Library" / "Application Support" / "fnm" / "node-versions" / "*" / "installation" / "bin"),
                        str(h / ".local" / "share" / "fnm" / "node-versions" / "*" / "installation" / "bin")):
            dirs += [Path(p) for p in sorted(glob.glob(pattern), reverse=True)]
    seen, out = set(), []
    for d in dirs:
        s = str(d)
        if s not in seen and d.is_dir():
            seen.add(s)
            out.append(s)
    return out


def search_path() -> str:
    parts = [p for p in os.environ.get("PATH", os.defpath).split(os.pathsep) if p]
    return os.pathsep.join(parts + [d for d in extra_bin_dirs() if d not in parts])


def find_binary(name: str) -> str | None:
    found = shutil.which(name, path=search_path())
    if found:
        return found
    return None


def clean_env(binary: str | None = None) -> dict[str, str]:
    """Allow-listed environment for CLI children: no API keys, so a subscription is never silently
    swapped for a metered key and no secret from our own environment reaches the CLI."""
    env = {k: v for k, v in os.environ.items() if k in _ENV_KEEP or k.startswith(_ENV_KEEP_PREFIXES)}
    path = search_path()
    if binary:
        path = str(Path(binary).resolve().parent) + os.pathsep + path
    env["PATH"] = path
    env.setdefault("HOME", str(home()))
    return env


def sandbox_dir() -> Path:
    """Empty private working directory for CLI children (no project files to read, nothing to leak)."""
    base = os.environ.get("BROBUDDY_CLI_SANDBOX")
    path = Path(base) if base else home() / ".brobuddy" / "cli-sandbox"
    try:
        path.mkdir(parents=True, exist_ok=True, mode=0o700)
    except OSError:
        path = Path(tempfile.mkdtemp(prefix="brobuddy-cli-"))
    return path


def _run(argv: list[str], timeout: float, binary: str | None = None) -> tuple[int | None, str]:
    """Run a short status command. Returns (exit code or None on timeout/error, stdout)."""
    try:
        proc = subprocess.run(argv, capture_output=True, timeout=timeout, env=clean_env(binary or argv[0]),
                              cwd=str(sandbox_dir()), stdin=subprocess.DEVNULL, check=False)
        return proc.returncode, proc.stdout[:_LIMIT].decode("utf-8", "replace")
    except (subprocess.TimeoutExpired, OSError, ValueError):
        return None, ""


def cli_version(binary: str) -> str | None:
    code, out = _run([binary, "--version"], 6)
    match = _VERSION.search(out) if code == 0 else None
    return match.group(0).rstrip(".") if match else None


def claude_signed_in(binary: str) -> bool | None:
    code, out = _run([binary, "auth", "status", "--json"], 10)
    if code is None:
        return None
    try:
        data = json.loads(out)
    except ValueError:
        return False if code != 0 else None
    return data.get("loggedIn") is True if isinstance(data, dict) and "loggedIn" in data else None


def codex_signed_in(binary: str) -> bool | None:
    code, out = _run([binary, "login", "status"], 10)
    if code is None:
        return None
    if code == 0:
        return True
    return False if "not logged in" in out.lower() or code == 1 else None


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def http_get_json(url: str, timeout: float = 1.0) -> Any:
    """GET a JSON document from a validated URL. No proxies, no redirects, bounded size, no credentials."""
    checked = urllib.parse.urlsplit(validate_base_url(url))
    if not is_loopback(checked.hostname):
        raise ValueError("loopback only")
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), _NoRedirect())
    request = urllib.request.Request(url, headers={"Accept": "application/json"})
    with opener.open(request, timeout=timeout) as response:
        if response.status != 200:
            raise ValueError("status")
        raw = response.read(_LIMIT + 1)
    if len(raw) > _LIMIT:
        raise ValueError("too large")
    return json.loads(raw)


_EMBED = re.compile(r"embed|bge-|nomic|minilm|rerank|whisper|tts|clip", re.I)
# Families that support tool calling well, best first. Unknown chat models rank after these.
_TOOL_FRIENDLY = ("qwen3", "qwen2.5", "gpt-oss", "llama3.3", "llama3.2", "llama3.1", "mistral-nemo", "mistral",
                  "gemma3", "phi4", "granite", "deepseek", "qwen")


def _clean_ids(rows: list[tuple[str, int]]) -> list[tuple[str, int]]:
    seen, out = set(), []
    for ident, size in rows:
        if ident and len(ident) <= 256 and ident.isprintable() and ident not in seen and not _EMBED.search(ident):
            seen.add(ident)
            out.append((ident, size))
    return out


def probe_ollama(base_url: str, timeout: float = 1.0) -> list[tuple[str, int]] | None:
    """Chat models installed in Ollama as (name, bytes), or None when the server doesn't answer."""
    root = base_url.rstrip("/").removesuffix("/v1")
    try:
        data = http_get_json(root + "/api/tags", timeout)
        rows = [(m.get("name") or m.get("model") or "", int(m.get("size") or 0))
                for m in data.get("models", []) if isinstance(m, dict) and isinstance(m.get("name") or m.get("model"), str)]
        return _clean_ids(rows)
    except (urllib.error.URLError, OSError, ValueError, TypeError, AttributeError):
        return None


def probe_lmstudio(base_url: str, timeout: float = 1.0) -> list[tuple[str, int]] | None:
    try:
        data = http_get_json(base_url.rstrip("/") + "/models", timeout)
        return _clean_ids([(m["id"], 0) for m in data.get("data", []) if isinstance(m, dict) and isinstance(m.get("id"), str)])
    except (urllib.error.URLError, OSError, ValueError, TypeError, AttributeError):
        return None


def best_local_model(models: list[tuple[str, int]]) -> str:
    """Pick a decent chat model: tool-friendly family first, then the largest that isn't enormous."""
    def rank(item: tuple[str, int]) -> tuple[int, int, int]:
        name, size = item
        family = next((i for i, f in enumerate(_TOOL_FRIENDLY) if f in name.lower()), len(_TOOL_FRIENDLY))
        fits = size <= 20_000_000_000  # unknown size (0) counts as fitting
        return family, 0 if fits else 1, -size if fits else size
    return min(models, key=rank)[0] if models else ""


@dataclass
class ProviderStatus:
    kind: str
    installed: bool | None = None
    version: str | None = None
    signed_in: bool | None = None
    running: bool | None = None
    key_configured: bool = False
    base_url: str | None = None
    models: list[dict[str, str]] = field(default_factory=list)
    status: str = "unknown"
    message: str = ""
    fix: str | None = None
    best_model: str = ""      # local kinds: default model chosen by best_local_model

    @property
    def available(self) -> bool:
        return self.status == "ready"

    def public(self) -> dict:
        info = K.KINDS[self.kind]
        return {"kind": self.kind, "label": info.label, "group": info.group, "installed": self.installed,
                "version": self.version, "signed_in": self.signed_in, "running": self.running,
                "key_configured": self.key_configured, "base_url": self.base_url, "models": self.models,
                "status": self.status, "available": self.available, "message": self.message, "fix": self.fix,
                "install_url": info.install_url}


# ---- plain-English messages -------------------------------------------------------------------------------
_NAMES = {K.CLAUDE_CLI: "Claude Code", K.CODEX_CLI: "Codex", K.OLLAMA: "Ollama", K.LMSTUDIO: "LM Studio"}
_LOGIN = {K.CLAUDE_CLI: "Open Terminal and run `claude` once, sign in, then press Check again.",
          K.CODEX_CLI: "Open Terminal and run `codex login` once, sign in, then press Check again."}
_INSTALL = {K.CLAUDE_CLI: "Install Claude Code from claude.com/product/claude-code, then run `claude` once to sign in.",
            K.CODEX_CLI: "Install Codex with `npm i -g @openai/codex`, then run `codex login` once.",
            K.OLLAMA: "Install Ollama from ollama.com, open it, then run `ollama pull qwen3` in Terminal.",
            K.LMSTUDIO: "Install LM Studio from lmstudio.ai, download a model, then start its local server."}


def friendly(kind: str, code: str) -> tuple[str, str | None]:
    """(sentence, next step) for an error/status code. Plain words, no secrets, no raw upstream text."""
    name = _NAMES.get(kind, K.KINDS[kind].label if kind in K.KINDS else "This provider")
    table = {
        "not_installed": (f"{name} isn't installed on this computer.", _INSTALL.get(kind)),
        "not_signed_in": (f"{name} isn't signed in \u2014 open Terminal and run `{K.KINDS[kind].binary}` once."
                          if kind in K.CLI_KINDS else f"{name} isn't signed in.", _LOGIN.get(kind)),
        "not_running": (f"{name} isn't running.", {K.OLLAMA: "Open the Ollama app (or run `ollama serve`), then press Check again.",
                                                  K.LMSTUDIO: "Open LM Studio and turn on the Local Server, then press Check again."}.get(kind)),
        "no_models": (f"{name} is running but has no chat model yet.",
                      {K.OLLAMA: "Run `ollama pull qwen3` in Terminal.", K.LMSTUDIO: "Download a model in LM Studio and load it."}.get(kind)),
        "no_model": (f"{name} can't find that model.", "Pick another model and try again."),
        "needs_key": ("Add your API key to use this.", None),
        "bad_key": ("The API key was rejected.", "Check the key and save it again."),
        "needs_url": ("Enter the server address to use this.", None),
        "rate_limited": (f"{name} says you've used up your limit for now.", "Wait a bit, or pick another provider."),
        "timeout": (f"{name} took too long to answer.", "Try again, or pick a faster model."),
        "empty_reply": (f"{name} answered with nothing.", "Try again or pick another model."),
        "unsafe_cli": (f"{name} turned on its own tools, so BroBuddy stopped it.", "Update BroBuddy, or use another provider."),
        "cancelled": ("Stopped.", None),
        "failed": (f"{name} didn't work this time.", "Press Test to see what's wrong."),
    }
    return table.get(code, table["failed"])


def status_for_cli(kind: str) -> ProviderStatus:
    info = K.KINDS[kind]
    binary = find_binary(info.binary or kind)
    st = ProviderStatus(kind=kind, installed=binary is not None)
    if kind == K.CLAUDE_CLI:
        st.models = list(K.CLAUDE_MODELS)
    if not binary:
        st.status = "not_installed"
        st.message, st.fix = friendly(kind, "not_installed")
        return st
    st.version = cli_version(binary)
    st.signed_in = claude_signed_in(binary) if kind == K.CLAUDE_CLI else codex_signed_in(binary)
    if st.signed_in is True:
        st.status, st.message = "ready", "Ready."
    elif st.signed_in is False:
        st.status = "not_signed_in"
        st.message, st.fix = friendly(kind, "not_signed_in")
    else:
        st.status, st.message = "unknown", f"{_NAMES[kind]} is installed but we couldn't tell if it's signed in. Press Test."
    return st


def _app_installed(kind: str) -> bool:
    if find_binary(K.KINDS[kind].binary or kind):
        return True
    if sys.platform == "darwin":
        app = {K.OLLAMA: "/Applications/Ollama.app", K.LMSTUDIO: "/Applications/LM Studio.app"}[kind]
        return Path(app).exists() or (home() / app[1:]).exists()
    if IS_WINDOWS:
        base = os.environ.get("LOCALAPPDATA", "")
        return bool(base) and (Path(base) / "Programs" / ("Ollama" if kind == K.OLLAMA else "LM Studio")).exists()
    return kind == K.LMSTUDIO and (home() / ".lmstudio").exists()


def status_for_local(kind: str, base_url: str | None = None) -> ProviderStatus:
    info = K.KINDS[kind]
    url = base_url or info.base_url or ""
    try:
        url = validate_base_url(url)
        if not is_loopback(urllib.parse.urlsplit(url).hostname):
            raise ValueError
    except ValueError:
        url = info.base_url or ""
    st = ProviderStatus(kind=kind, base_url=url, installed=_app_installed(kind))
    models = (probe_ollama if kind == K.OLLAMA else probe_lmstudio)(url)
    st.running = models is not None
    if models is None:
        code = "not_running" if st.installed else "not_installed"
        st.status = code
        st.message, st.fix = friendly(kind, code)
        return st
    st.models = [{"id": m, "name": m} for m, _ in models]
    st.best_model = best_local_model(models)
    if not models:
        st.status = "no_models"
        st.message, st.fix = friendly(kind, "no_models")
    else:
        st.status, st.message = "ready", "Ready."
    return st


def status_for_api(kind: str, key_configured: bool, base_url: str | None = None) -> ProviderStatus:
    info = K.KINDS[kind]
    st = ProviderStatus(kind=kind, key_configured=key_configured, base_url=base_url or info.base_url)
    if kind == K.OPENAI_COMPATIBLE and not st.base_url:
        st.status = "needs_url"
    elif not key_configured and kind != K.OPENAI_COMPATIBLE:
        st.status = "needs_key"
    else:
        st.status = "ready"
    if st.status == "ready":
        st.message = "Ready." if not info.needs_model else "Saved. Pick a model to use it."
    else:
        st.message, st.fix = friendly(kind, st.status)
    return st


def detect_all(key_configured: dict[str, bool] | None = None, base_urls: dict[str, str] | None = None,
               ) -> list[ProviderStatus]:
    """Detect every provider kind (in parallel). Order of the result is the order of K.ALL_KINDS."""
    keys, urls = key_configured or {}, base_urls or {}
    jobs: dict[str, Callable[[], ProviderStatus]] = {}
    for kind in K.ALL_KINDS:
        if kind in K.CLI_KINDS:
            jobs[kind] = lambda kind=kind: status_for_cli(kind)
        elif kind in K.LOCAL_KINDS:
            jobs[kind] = lambda kind=kind: status_for_local(kind, urls.get(kind))
        else:
            jobs[kind] = lambda kind=kind: status_for_api(kind, bool(keys.get(kind)), urls.get(kind))
    with concurrent.futures.ThreadPoolExecutor(max_workers=len(jobs)) as pool:
        futures = {kind: pool.submit(job) for kind, job in jobs.items()}
        result = []
        for kind in K.ALL_KINDS:
            try:
                result.append(futures[kind].result())
            except Exception:  # noqa: BLE001 - one broken probe must not hide the others
                result.append(ProviderStatus(kind=kind, status="unknown", message="Couldn't check this one."))
    return result


_cache: dict[str, Any] = {"at": 0.0, "value": None, "key": None}
_cache_lock = threading.Lock()


def cached_detect(key_configured: dict[str, bool] | None = None, base_urls: dict[str, str] | None = None,
                  max_age: float = 30.0, force: bool = False) -> list[ProviderStatus]:
    """detect_all() with a small time-based cache (CLI status commands take a moment)."""
    key = (tuple(sorted((key_configured or {}).items())), tuple(sorted((base_urls or {}).items())))
    with _cache_lock:
        fresh = _cache["value"] is not None and _cache["key"] == key and time.monotonic() - _cache["at"] < max_age
        if fresh and not force:
            return _cache["value"]
    value = detect_all(key_configured, base_urls)
    with _cache_lock:
        _cache.update(at=time.monotonic(), value=value, key=key)
    return value


# ---- default order + per-tier resolution -----------------------------------------------------------------
def recommend(statuses: list[ProviderStatus]) -> tuple[str | None, str]:
    """signed-in Claude Code > signed-in Codex > Ollama > LM Studio > API key (with a default model)."""
    by = {s.kind: s for s in statuses}
    reasons = {K.CLAUDE_CLI: "Claude Code is installed and signed in.", K.CODEX_CLI: "Codex is installed and signed in.",
               K.OLLAMA: "Ollama is running with a chat model.", K.LMSTUDIO: "LM Studio is running with a model."}
    for kind in (K.CLAUDE_CLI, K.CODEX_CLI, K.OLLAMA, K.LMSTUDIO):
        if kind in by and by[kind].status == "ready":
            return kind, reasons[kind]
    for kind in K.API_KINDS:
        st = by.get(kind)
        if st and st.key_configured and st.status == "ready" and not K.KINDS[kind].needs_model:
            return kind, "Your API key is saved."
    return None, "Nothing is ready yet. Sign in to Claude Code or Codex, start Ollama, or add an API key."


def default_model(kind: str, tier: str, statuses: list[ProviderStatus]) -> str:
    if kind in K.LOCAL_KINDS:
        return next((s.best_model for s in statuses if s.kind == kind), "")
    return K.static_default_model(kind, tier)


def resolve(provider: str, model: str, tier: str, statuses: list[ProviderStatus]) -> tuple[str, str] | None:
    """(kind, model) a tier would use right now, or None if nothing usable."""
    kind = provider
    if provider == K.AUTO:
        kind = recommend(statuses)[0]
        if kind is None:
            return None
        model = ""
    chosen = (model or "").strip() or default_model(kind, tier, statuses)
    if not chosen and (K.KINDS[kind].needs_model or kind in K.LOCAL_KINDS):
        return None
    return kind, chosen
