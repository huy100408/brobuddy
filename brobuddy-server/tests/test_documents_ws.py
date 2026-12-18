"""Dropped documents on /ws/agent: master-only, local extraction, reading card, refusals."""
import asyncio
import json
from types import SimpleNamespace

from brobuddy_core.security.approvals import ApprovalManager
from brobuddy_server.agent_channel.ws_agent import AgentWebSocketManager
from brobuddy_server.auth import DEVICE, MASTER


class WS:
    def __init__(self, kind):
        self.sent = []
        self.state = SimpleNamespace(auth_kind=kind)

    async def accept(self, subprotocol=None):
        pass

    async def send_text(self, text):
        self.sent.append(json.loads(text))


class Agent:
    def __init__(self):
        self.prompts = []

    async def execute_task(self, prompt, **kwargs):
        self.prompts.append(prompt)
        return "It says hi (p. 1)."


async def run(kind, payload):
    agent = Agent()
    manager = AgentWebSocketManager(ApprovalManager(), agent=agent)
    ws = WS(kind)
    await manager.connect(ws)
    await manager.handle_message(ws, payload)
    if manager._current_task:
        await manager._current_task
    return agent, ws.sent


def test_master_drop_reads_locally_and_cites(tmp_path):
    doc = tmp_path / "hello.txt"
    doc.write_text("Hi from the file")
    agent, sent = asyncio.run(run(MASTER, {"type": "command", "text": "", "language": "en",
                                           "documents": [{"path": str(doc)}]}))
    card = next(p for p in sent if p["type"] == "document_reading")
    assert card == {"type": "document_reading", "status": "reading", "name": "hello.txt", "kind": "text",
                    "pages": 1, "paginated": False, "chars": 16}
    [prompt] = agent.prompts
    assert "[part 1]\nHi from the file" in prompt and "Summarize this document" in prompt
    assert str(tmp_path) not in json.dumps(card)  # the card never carries the folder
    status = [p["detail"] for p in sent if p["type"] == "status" and "detail" in p]
    assert status and all("Hi from the file" not in d for d in status)  # no document text in status lines


def test_device_token_cannot_name_mac_paths(tmp_path):
    doc = tmp_path / "secret.txt"
    doc.write_text("x")
    agent, sent = asyncio.run(run(DEVICE, {"type": "command", "text": "read", "documents": [{"path": str(doc)}]}))
    assert agent.prompts == [] and sent[-1]["type"] == "error"


def test_sensitive_drop_is_refused_with_card(tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path))
    (tmp_path / ".ssh").mkdir()
    key = tmp_path / ".ssh" / "id_rsa"
    key.write_text("PRIVATE")
    agent, sent = asyncio.run(run(MASTER, {"type": "command", "text": "", "documents": [{"path": str(key)}]}))
    assert agent.prompts == []
    card = next(p for p in sent if p["type"] == "document_reading")
    assert card["status"] == "refused" and card["code"] == "sensitive" and "PRIVATE" not in json.dumps(sent)


def test_vietnamese_default_directive_and_question_kept(tmp_path):
    doc = tmp_path / "bai.md"
    doc.write_text("Nội dung")
    agent, _ = asyncio.run(run(MASTER, {"type": "command", "text": "", "language": "vi", "documents": [{"path": str(doc)}]}))
    assert agent.prompts[0].endswith("User Directive: Tóm tắt tài liệu này, có ghi số trang.")
    agent, _ = asyncio.run(run(MASTER, {"type": "command", "text": "who wrote it?", "documents": [{"path": str(doc)}]}))
    assert agent.prompts[0].endswith("User Directive: who wrote it?")
