"""The provider kinds BroBuddy desktop can talk to, and the plain-English words for each."""
from __future__ import annotations

from dataclasses import dataclass

CLAUDE_CLI = "claude_cli"
CODEX_CLI = "codex_cli"
OLLAMA = "ollama"
LMSTUDIO = "lmstudio"
ANTHROPIC_API = "anthropic_api"
OPENAI_API = "openai_api"
GEMINI_API = "gemini_api"
OPENROUTER_API = "openrouter_api"
OPENAI_COMPATIBLE = "openai_compatible"
AUTO = "auto"

CLI_KINDS = (CLAUDE_CLI, CODEX_CLI)
LOCAL_KINDS = (OLLAMA, LMSTUDIO)
API_KINDS = (ANTHROPIC_API, OPENAI_API, GEMINI_API, OPENROUTER_API, OPENAI_COMPATIBLE)
ALL_KINDS = CLI_KINDS + LOCAL_KINDS + API_KINDS

TIERS = ("light", "normal", "hard", "very_hard_frontend")


@dataclass(frozen=True)
class KindInfo:
    kind: str
    label: str
    group: str                       # subscription | local | api_key
    protocol: str | None             # wire protocol for HTTP kinds
    base_url: str | None             # fixed or default endpoint; None for CLIs / user-supplied
    install_url: str | None = None
    binary: str | None = None        # CLI executable name
    base_url_editable: bool = False  # may the user change the endpoint?
    needs_model: bool = False        # must the user pick a model (no sane default)?


KINDS: dict[str, KindInfo] = {k.kind: k for k in (
    KindInfo(CLAUDE_CLI, "Claude Code (your Claude subscription)", "subscription", None, None,
             "https://claude.com/product/claude-code", binary="claude"),
    KindInfo(CODEX_CLI, "Codex (your ChatGPT subscription)", "subscription", None, None,
             "https://developers.openai.com/codex/cli", binary="codex"),
    KindInfo(OLLAMA, "Ollama (runs on this computer)", "local", "openai", "http://127.0.0.1:11434/v1",
             "https://ollama.com/download", binary="ollama", base_url_editable=True),
    KindInfo(LMSTUDIO, "LM Studio (runs on this computer)", "local", "openai", "http://127.0.0.1:1234/v1",
             "https://lmstudio.ai", binary="lms", base_url_editable=True),
    KindInfo(ANTHROPIC_API, "Anthropic API key", "api_key", "anthropic", "https://api.anthropic.com/v1"),
    KindInfo(OPENAI_API, "OpenAI API key", "api_key", "openai", "https://api.openai.com/v1", needs_model=True),
    KindInfo(GEMINI_API, "Google Gemini API key", "api_key", "openai",
             "https://generativelanguage.googleapis.com/v1beta/openai", needs_model=True),
    KindInfo(OPENROUTER_API, "OpenRouter API key", "api_key", "openai", "https://openrouter.ai/api/v1",
             needs_model=True),
    KindInfo(OPENAI_COMPATIBLE, "Other OpenAI-compatible server", "api_key", "openai", None,
             base_url_editable=True, needs_model=True),
)}

# Static model aliases for the CLIs (the CLIs resolve these themselves).
CLAUDE_MODELS = [{"id": "haiku", "name": "Haiku (fast)"}, {"id": "sonnet", "name": "Sonnet"},
                 {"id": "opus", "name": "Opus (smartest)"}]
_CLAUDE_TIER_MODEL = {"light": "haiku", "normal": "sonnet", "hard": "opus", "very_hard_frontend": "opus"}
_ANTHROPIC_TIER_MODEL = {"light": "claude-haiku-5-5", "normal": "claude-sonnet-5-5",
                         "hard": "claude-opus-5-5", "very_hard_frontend": "claude-opus-5-5"}


def static_default_model(kind: str, tier: str) -> str:
    """Model a kind uses for a tier when the user didn't pick one ('' = the CLI/server default)."""
    if kind == CLAUDE_CLI:
        return _CLAUDE_TIER_MODEL.get(tier, "sonnet")
    if kind == ANTHROPIC_API:
        return _ANTHROPIC_TIER_MODEL.get(tier, "claude-sonnet-5-5")
    return ""
