"""Build the right client object for a provider kind."""
from __future__ import annotations

from pathlib import Path

from brobuddy_core.provider import ProviderClient
from brobuddy_core.providers import kinds as K
from brobuddy_core.providers.claude_cli import ClaudeCliClient
from brobuddy_core.providers.cli_base import CliClient
from brobuddy_core.providers.codex_cli import CodexCliClient


def make_client(kind: str, model: str, *, base_url: str | None = None, api_key: str = "", timeout: float = 60,
                binary: str | None = None, sandbox: Path | None = None) -> ProviderClient:
    """`kind` must be a concrete kind (resolve "auto" first). HTTP kinds validate their URL here."""
    info = K.KINDS.get(kind)
    if info is None:
        raise ValueError("Unknown provider.")
    if kind == K.CLAUDE_CLI:
        return ClaudeCliClient(model, binary=binary, timeout=max(timeout, 300), sandbox=sandbox)
    if kind == K.CODEX_CLI:
        return CodexCliClient(model, binary=binary, timeout=max(timeout, 300), sandbox=sandbox)
    url = base_url or info.base_url
    if not url or not info.protocol:
        raise ValueError("This provider needs a server address.")
    client = ProviderClient(url, info.protocol, model, api_key, timeout=timeout)
    client.kind = kind
    return client


__all__ = ["make_client", "CliClient", "ClaudeCliClient", "CodexCliClient"]
