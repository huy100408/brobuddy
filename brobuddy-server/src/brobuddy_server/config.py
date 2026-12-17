"""
Configuration schema and loader for BroBuddy Communication Server.
"""

from __future__ import annotations

import ipaddress
import logging
import os
import secrets
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Dict, List, Optional

from brobuddy_core.branding import data_dir, env, legacy_data_dir

logger = logging.getLogger("brobuddy.server.config")

# Shorter tokens resist guessing poorly; this also catches the old shipped default.
MIN_TOKEN_LENGTH = 24
# The Mac app reads the same token from here (see KeychainHelper.swift).
KEYCHAIN_SERVICE = "com.jarvis.companion.auth"
KEYCHAIN_ACCOUNT = "jarvis_server_token"


class ConfigError(RuntimeError):
    """A configuration the server must refuse to start with."""


def is_weak_token(token: Optional[str]) -> bool:
    token = (token or "").strip()
    return len(token) < MIN_TOKEN_LENGTH


def is_loopback_host(host: str) -> bool:
    host = (host or "").strip().strip("[]").lower()
    if host == "localhost":
        return True
    try:
        return ipaddress.ip_address(host).is_loopback
    except ValueError:
        return False


def effective_bind_host(requested: str, remote_access_enabled: bool) -> str:
    """Loopback unless the user turned remote access on; then every interface.

    A non-loopback --host (old launchers pass 0.0.0.0) is ignored while remote
    access is off, so the loopback default holds whatever started the server.
    """
    if not remote_access_enabled:
        return requested if is_loopback_host(requested) else "127.0.0.1"
    return "0.0.0.0" if is_loopback_host(requested) else requested


def mirror_token_to_keychain(token: str) -> None:
    """Best effort: copy the token to the login Keychain for the Mac app."""
    if sys.platform != "darwin":
        return
    try:
        from keyring.backends.macOS import Keyring
        Keyring().set_password(KEYCHAIN_SERVICE, KEYCHAIN_ACCOUNT, token)
    except Exception as exc:
        logger.warning("Could not mirror the server token to the Keychain (%s)", type(exc).__name__)

try:
    import tomllib  # Python 3.11+
except ImportError:
    try:
        import tomli as tomllib  # type: ignore
    except ImportError:
        tomllib = None  # type: ignore


@dataclass
class ServerSettings:
    host: str = "127.0.0.1"
    port: int = 20129
    auth_token: str = ""
    # Extra exact origins allowed besides http://127.0.0.1:<port> and http://localhost:<port>.
    cors_origins: List[str] = field(default_factory=list)
    max_queue_depth: int = 2


@dataclass
class ScreenSettings:
    fps: int = 30
    scale: float = 1.0
    quality: int = 80
    format: str = "jpeg"
    capture_cursor: bool = True


@dataclass
class AgentSettings:
    voice_enabled: bool = True
    tts_language: str = "en"
    approval_timeout_seconds: int = 120


@dataclass
class ServerConfig:
    server: ServerSettings = field(default_factory=ServerSettings)
    screen: ScreenSettings = field(default_factory=ScreenSettings)
    agent: AgentSettings = field(default_factory=AgentSettings)

    @classmethod
    def load(cls, config_path: Optional[str | Path] = None) -> ServerConfig:
        cfg = cls()

        # 1. Attempt loading from TOML file
        target_path: Optional[Path] = None
        if config_path:
            p = Path(config_path).expanduser().resolve()
            if p.exists():
                target_path = p
        else:
            default_p = (data_dir() / "server_config.toml").resolve()
            if default_p.exists():
                target_path = default_p

        if target_path and tomllib is not None:
            try:
                with open(target_path, "rb") as f:
                    data = tomllib.load(f)
                cfg._apply_dict(data)
            except Exception as e:
                import sys
                sys.stderr.write(f"Warning: Failed to parse server config file {target_path}: {e}\n")

        # 2. Environment variable overrides
        if env("SERVER_HOST") is not None:
            cfg.server.host = env("SERVER_HOST").strip()
        if env("SERVER_PORT") is not None:
            try:
                cfg.server.port = int(env("SERVER_PORT").strip())
            except ValueError:
                pass
        if env("SERVER_TOKEN") is not None:
            cfg.server.auth_token = env("SERVER_TOKEN").strip()
        if env("SERVER_FPS") is not None:
            try:
                cfg.screen.fps = max(1, min(60, int(env("SERVER_FPS").strip())))
            except ValueError:
                pass
        if env("SERVER_SCALE") is not None:
            try:
                cfg.screen.scale = max(0.1, min(1.0, float(env("SERVER_SCALE").strip())))
            except ValueError:
                pass
        if env("SERVER_QUALITY") is not None:
            try:
                cfg.screen.quality = max(10, min(100, int(env("SERVER_QUALITY").strip())))
            except ValueError:
                pass

        # 3. An explicit token must be strong; otherwise use the persistent random one.
        if cfg.server.auth_token:
            check_explicit_token(cfg.server.auth_token)
        else:
            cfg.server.auth_token = resolve_or_create_token()

        return cfg

    def _apply_dict(self, data: Dict[str, Any]) -> None:
        if "server" in data and isinstance(data["server"], dict):
            s = data["server"]
            if "host" in s:
                self.server.host = str(s["host"])
            if "port" in s:
                self.server.port = int(s["port"])
            if "auth_token" in s:
                self.server.auth_token = str(s["auth_token"])
            if "cors_origins" in s and isinstance(s["cors_origins"], list):
                self.server.cors_origins = [str(x) for x in s["cors_origins"]]
            if "max_queue_depth" in s:
                self.server.max_queue_depth = int(s["max_queue_depth"])

        if "screen" in data and isinstance(data["screen"], dict):
            sc = data["screen"]
            if "fps" in sc:
                self.screen.fps = max(1, min(60, int(sc["fps"])))
            if "scale" in sc:
                self.screen.scale = max(0.1, min(1.0, float(sc["scale"])))
            if "quality" in sc:
                self.screen.quality = max(10, min(100, int(sc["quality"])))
            if "format" in sc:
                self.screen.format = str(sc["format"]).lower()
            if "capture_cursor" in sc:
                self.screen.capture_cursor = bool(sc["capture_cursor"])

        if "agent" in data and isinstance(data["agent"], dict):
            ag = data["agent"]
            if "voice_enabled" in ag:
                self.agent.voice_enabled = bool(ag["voice_enabled"])
            if "tts_language" in ag:
                self.agent.tts_language = str(ag["tts_language"])
            if "approval_timeout_seconds" in ag:
                self.agent.approval_timeout_seconds = int(ag["approval_timeout_seconds"])


def check_explicit_token(token: str) -> None:
    """A token passed through env, config or --token is never replaced silently."""
    if is_weak_token(token):
        raise ConfigError(
            "Refusing to start: the configured server token is a known default or shorter than "
            f"{MIN_TOKEN_LENGTH} characters. Remove it so BroBuddy generates a random one, "
            "or set a long random value.")


def _read_token(path: Path) -> str:
    try:
        return path.read_text("utf-8").strip()
    except OSError:
        return ""


def resolve_or_create_token(home: Optional[Path] = None) -> str:
    """The persistent random token in ~/.brobuddy/server_token, created once (0600).

    A strong saved token is never overwritten. A missing, empty, short or legacy
    default token is replaced with a fresh ``secrets.token_urlsafe(32)``.
    """
    token_file = data_dir(home) / "server_token"
    saved = _read_token(token_file)
    if not saved:
        saved = _read_token(legacy_data_dir(home) / "server_token")  # install from before the rename
        if not is_weak_token(saved):
            _write_token(token_file, saved)
            return saved
    elif not is_weak_token(saved):
        try:
            if token_file.stat().st_mode & 0o077:
                os.chmod(token_file, 0o600)
        except OSError:
            pass
        return saved
    if saved:
        logger.warning("The saved server token was a legacy default or too short; generated a new random token.")
    token = secrets.token_urlsafe(32)
    _write_token(token_file, token)
    mirror_token_to_keychain(token)
    return token


def _write_token(token_file: Path, token: str) -> None:
    token_file.parent.mkdir(parents=True, exist_ok=True)
    tmp = token_file.with_name(f".server_token.{os.getpid()}.tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(token)
        os.replace(tmp, token_file)
    finally:
        if tmp.exists():
            tmp.unlink()
