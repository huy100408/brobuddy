"""Guide model calls use the AI picked in Settings (router), never the legacy bridge endpoint."""
import asyncio
from types import SimpleNamespace

from brobuddy_core.guide.runtime import GuideRuntime
from brobuddy_core.router import ModelRouter, TierConfig


class Client:
    protocol = "anthropic"
    model = "claude-cli"
    kind = "claude_cli"

    def __init__(self):
        self.calls = []

    async def generate(self, messages, system=None, tools=None):
        self.calls.append(messages)
        return {"content": [{"type": "text", "text": "OK"}]}


def test_guide_generate_uses_router_not_legacy_bridge():
    client = Client()
    router = ModelRouter(enabled=True, tiers={"normal": TierConfig(model="m")}, client_factory=lambda cfg: client)

    def legacy():
        raise AssertionError("legacy bridge must not be used when the router is on")

    agent = SimpleNamespace(model_router=router, _configured_provider=legacy)
    runtime = GuideRuntime.__new__(GuideRuntime)
    runtime.agent = agent
    out = asyncio.run(runtime.generate("sys", "where is it", "aW1n"))
    assert out == "OK"
    content = client.calls[0][0]["content"]
    assert content[1]["type"] == "image" and content[1]["source"]["data"] == "aW1n"
