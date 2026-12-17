"""
Configuration module for BroBuddy Core.
Uses standard library dataclasses for zero-dependency portability.
"""

from __future__ import annotations

import os
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Dict, List, Literal, Optional

from brobuddy_core.branding import env, support_dir

# Use standard library tomllib on Python 3.11+, fallback to tomli or basic parser
try:
    import tomllib  # type: ignore
except ImportError:
    try:
        import tomli as tomllib  # type: ignore
    except ImportError:
        tomllib = None  # type: ignore


@dataclass
class BridgeConfig:
    base_url: str = "http://127.0.0.1:11434/v1"
    model: str = "llama3.2"
    format: Literal["openai", "anthropic"] = "openai"
    timeout_seconds: int = 180


@dataclass
class SecurityConfig:
    audit_log_path: str = "~/Library/Application Support/BroBuddy/core/audit.jsonl"
    approval_timeout_seconds: int = 120
    strict_mode: bool = True
    auto_approve_reads: bool = True
    enforce_masked_secrets: bool = True
    # Safe Turbo Mode: auto-run SAFE + DANGEROUS (non-sensitive) actions without
    # blocking modals. Actions rated CRITICAL (destructive shell, credentials,
    # keychain, sudo, disk writes) or requires_human (egress after untrusted input,
    # unverifiable commands) always pause for a human. The rating is heuristic.
    turbo_mode: bool = False
    # Auto-Approve / Autonomous Mode: approve SAFE and DANGEROUS actions without a modal;
    # CRITICAL and requires_human actions still pause for a human.
    auto_approve: bool = False


@dataclass
class VisionConfig:
    fps: float = 2.0
    max_dimension: int = 1280
    jpeg_quality: int = 80
    capture_cursor: bool = True


@dataclass
class VoiceConfig:
    wake_word_enabled: bool = True
    wake_words: List[str] = field(default_factory=lambda: ["hey brobuddy", "brobuddy"])
    language: str = "en"
    google_tts_enabled: bool = True
    speed: float = 1.0
    # How BroBuddy addresses the user in English speech ("Sir", "Ma'am", a name).
    honorific: str = "Sir"
    # The user's own name, required for Vietnamese speech and prompts.
    user_name: str = ""
    vi_address_prefix: str | None = None  # None retains the legacy honorific-based choice.
    pronouns: str = ""
    # TTS engine: "kokoro" / legacy "auto" (local English), "fish" (cloud),
    # or "native" (client-side AVSpeech only). Secrets are never stored here.
    tts_engine: str = "auto"
    kokoro_voice: str = "af_heart"
    # Speak each sentence as the model writes it instead of after the whole reply.
    streaming_tts: bool = True


@dataclass
class ServerConfig:
    server_ws_url: str = "ws://127.0.0.1:20129/ws/agent"
    server_token: str = ""


@dataclass
class HarnessConfig:
    """Bounds for one agent run; defaults preserve the existing loop behavior."""
    max_iterations: int = 15
    tool_timeout_seconds: int = 300
    turn_timeout_seconds: int = 900
    max_tool_output_bytes: int = 16000


@dataclass
class BroBuddyCoreConfig:
    bridge: BridgeConfig = field(default_factory=BridgeConfig)
    security: SecurityConfig = field(default_factory=SecurityConfig)
    vision: VisionConfig = field(default_factory=VisionConfig)
    voice: VoiceConfig = field(default_factory=VoiceConfig)
    server: ServerConfig = field(default_factory=ServerConfig)
    harness: HarnessConfig = field(default_factory=HarnessConfig)

    def resolved_audit_path(self) -> Path:
        return Path(os.path.expanduser(self.security.audit_log_path)).resolve()

    @classmethod
    def load(cls, path: Optional[str | Path] = None) -> BroBuddyCoreConfig:
        return load_config(path)

    @classmethod
    def model_validate(cls, data: Dict[str, Any]) -> BroBuddyCoreConfig:
        bridge_data = data.get("provider", {})
        security_data = data.get("security", {})
        vision_data = data.get("vision", {})
        voice_data = data.get("voice", {})
        server_data = data.get("server", {})
        harness_data = data.get("harness", {})

        return cls(
            bridge=BridgeConfig(**{k: v for k, v in bridge_data.items() if hasattr(BridgeConfig, k)}),
            security=SecurityConfig(**{k: v for k, v in security_data.items() if hasattr(SecurityConfig, k)}),
            vision=VisionConfig(**{k: v for k, v in vision_data.items() if hasattr(VisionConfig, k)}),
            voice=VoiceConfig(**{k: v for k, v in voice_data.items() if hasattr(VoiceConfig, k)}),
            server=ServerConfig(**{k: v for k, v in server_data.items() if hasattr(ServerConfig, k)}),
            harness=HarnessConfig(**{k: v for k, v in harness_data.items() if hasattr(HarnessConfig, k)}),
        )


def _parse_simple_toml(content: str) -> Dict[str, Any]:
    """Lightweight fallback parser for simple key-value TOML when tomllib is absent."""
    result: Dict[str, Any] = {}
    current_section: Dict[str, Any] = result
    for line in content.splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("[") and line.endswith("]"):
            section_name = line[1:-1].strip()
            new_section: Dict[str, Any] = {}
            result[section_name] = new_section
            current_section = new_section
            continue
        if "=" in line:
            key, val = line.split("=", 1)
            key = key.strip()
            val = val.strip()
            if val.startswith('"') and val.endswith('"'):
                parsed_val: Any = val[1:-1]
            elif val.lower() == "true":
                parsed_val = True
            elif val.lower() == "false":
                parsed_val = False
            elif val.startswith("[") and val.endswith("]"):
                items = [item.strip().strip('"').strip("'") for item in val[1:-1].split(",") if item.strip()]
                parsed_val = items
            else:
                try:
                    parsed_val = float(val) if "." in val else int(val)
                except ValueError:
                    parsed_val = val
            current_section[key] = parsed_val
    return result


def load_config(path: Optional[str | Path] = None) -> BroBuddyCoreConfig:
    """Load configuration from file or defaults with environment variable overrides."""
    config_dict: Dict[str, Any] = {}
    search_paths = []

    if path:
        search_paths.append(Path(os.path.expanduser(str(path))))
    else:
        env_config = env("CORE_CONFIG")
        if env_config:
            search_paths.append(Path(os.path.expanduser(env_config)))
        # Only the user's own config folders: a config.toml in whatever directory the server
        # starts from must not be able to enable auto-approve or swap the model endpoint.
        search_paths.extend([
            support_dir() / "core" / "config.toml",
            Path.home() / ".config" / "brobuddy" / "core.toml",
        ])

    for target in search_paths:
        if target.is_file():
            try:
                raw_text = target.read_text(encoding="utf-8")
                if tomllib is not None:
                    config_dict = tomllib.loads(raw_text)
                else:
                    config_dict = _parse_simple_toml(raw_text)
                break
            except Exception as e:
                sys.stderr.write(f"Warning: Failed to parse config file {target}: {e}\n")

    config = BroBuddyCoreConfig.model_validate(config_dict)

    # Apply Environment Overrides
    overrides = (
        ("PROVIDER_URL", config.bridge, "base_url"),
        ("MODEL", config.bridge, "model"),
        ("AUDIT_LOG_PATH", config.security, "audit_log_path"),
        ("SERVER_TOKEN", config.server, "server_token"),
    )
    for name, section, attr in overrides:
        value = env(name)
        if value:
            setattr(section, attr, value)

    return config
