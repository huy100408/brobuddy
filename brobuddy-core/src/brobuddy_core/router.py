"""Opt-in model selection. A turn owns retries; no tool is executed by the router."""
from __future__ import annotations

import asyncio
import json
import re
import time
from dataclasses import dataclass, field, replace
from typing import Awaitable, Callable

from brobuddy_core.local_commands import LocalAction, identity_reply, plan_local
from brobuddy_core.events import AgentThoughtEvent, RouterDecisionEvent
from brobuddy_core.provider import ProviderClient, ProviderError, retryable_error
from brobuddy_core.providers import detect, kinds as K
from brobuddy_core.providers.factory import make_client

LOCAL_INSTANT = "local_instant"
LIGHT = "light"
NORMAL = "normal"
HARD = "hard"
VERY_HARD_FRONTEND = "very_hard_frontend"
# Tier names; the model is chosen per provider ("" = the provider's default for that tier).
DEFAULT_MODELS = {LIGHT: "", NORMAL: "", HARD: "", VERY_HARD_FRONTEND: ""}


@dataclass(frozen=True)
class TierConfig:
    """One tier's provider choice. `provider` is a kind from providers.kinds, or "auto" (best detected one).

    For HTTP kinds that need an endpoint/key, `base_url`/`secret_account` come from the provider-level
    settings (the server fills them in); `protocol` is derived from the kind.
    """
    model: str
    base_url: str = ""
    protocol: str = "openai"
    enabled: bool = True
    secret_account: str | None = field(default=None, repr=False)
    provider: str = K.OPENAI_COMPATIBLE
    tier: str = ""   # filled in by ModelRouter; lets "auto" pick the right default model per tier


def default_tiers() -> dict[str, TierConfig]:
    return {tier: TierConfig(model, provider=K.AUTO) for tier, model in DEFAULT_MODELS.items()}


_FAILURE = re.compile(
    r"\b(?:(?:it|that|this|still) (?:has |is )?(?:failed|broken)|(?:didn't|doesn't|did not|does not) work|"
    r"not working|vẫn (?:lỗi|(?:chưa|không) (?:được|chạy|hoạt động))|không thành công|thất bại)\b"
)
_COMPLEX = re.compile(r"\b(?:debug(?:ging)?|troubleshoot|traceback|stack trace|refactor(?:ing)?|multi[- ]file|security|credentials?|permissions?|keychain|firewall|auth(?:entication|orization)?|sudo|sửa lỗi|gỡ lỗi|bảo mật|phân quyền|nhiều (?:tệp|file)|tái cấu trúc)\b|(?:terminal|shell|build).{0,60}(?:error|fail|fix|lỗi)|(?:fix|repair).{0,60}(?:error|terminal|shell)")
_FRONTEND = re.compile(r"\b(?:front[- ]?end|ui|ux|dashboard|website|web app|landing page|canvas|three\.?js|webgl|visuali[sz]ations?|interactive chart|giao diện|trực quan hóa|trang web|biểu đồ tương tác)\b")
_CREATE = re.compile(r"\b(?:generate|build|redesign|implement|create|design|render|draw|code|make|write|complex|interactive|animate|tạo|thiết kế|xây dựng|vẽ|viết|tương tác)\b")
_LIGHT = re.compile(r"^(?:hi|hello|hey|thanks|thank you|xin chào|cảm ơn|what (?:is|are)|what's|define|explain|briefly explain|classify|tag|extract memor\w*|confirm|giải thích|phân loại|gắn thẻ|xác nhận)\b|\b(?:ambient bubble|voice confirmation|intent classification|memory extraction)\b")
_WORK = re.compile(r"\b(?:draft|research|plan|browse|search|find|email|compare|schedule|open|click|summarize|mở|tìm|viết|soạn|nghiên cứu|lập kế hoạch|tóm tắt)\b")
_STEPS = re.compile(r"\b(\d{1,4})[ -]+(?:steps?|bước)\b")
_LIGHT_HINTS = {"ambient_bubble", "tagging", "intent_classification", "memory_extraction", "voice_confirmation"}


def _heuristic(text: str, attachments: bool, hints: tuple[str, ...], previous: str | None) -> tuple[str, str]:
    text = text.casefold().strip().replace("’", "'")
    if _FAILURE.search(text) or text.rstrip(".!?") in {"failed", "không được", "không chạy"}:
        return HARD, "user_reported_failure"
    if text.rstrip(".!?") in {"continue", "go on", "tiếp tục", "do it"} and previous in DEFAULT_MODELS:
        return previous, "continuation"
    if _COMPLEX.search(text) or {"debug", "terminal_auto_fix", "security_plan"}.intersection(hints):
        return HARD, "complex_work"
    if _FRONTEND.search(text) and (_CREATE.search(text) or not (_LIGHT.search(text) or _WORK.search(text))):
        return VERY_HARD_FRONTEND, "visual_generation"
    if (len(hints) >= 5 or any(int(n) >= 5 for n in _STEPS.findall(text))
            or len(re.findall(r"\b(?:click|type|select|open|drag|press|nhấn|bấm|chọn|kéo|mở|nhập)\b", text)) >= 5):
        return HARD, "long_workflow"
    if attachments:
        return NORMAL, "attachments"
    if _LIGHT_HINTS.intersection(hints):
        return LIGHT, "background_task"
    if hints or len(text) > 240 or _WORK.search(text):
        return NORMAL, "desktop_work"
    if _LIGHT.search(text) or text.endswith("là gì?"):
        return LIGHT, "short_request"
    return NORMAL, "uncertain"


def _client(config: TierConfig) -> ProviderClient:
    """Keyless client for a tier (CLIs, local servers, or a keyless compatible server).

    Anything that needs a stored key goes through the server's credential-aware factory instead."""
    if config.secret_account:
        raise ValueError("A credential resolver is required.")
    kind, model, tier = config.provider, config.model, config.tier or NORMAL
    if kind == K.AUTO:
        resolved = detect.resolve(K.AUTO, model, tier, detect.cached_detect())
        if resolved is None:
            raise ProviderError("No AI is ready yet.", code="not_installed", friendly=detect.friendly(K.CLAUDE_CLI, "not_installed")[0])
        kind, model = resolved
    elif not model:
        model = detect.default_model(kind, tier, detect.cached_detect()) if kind in K.LOCAL_KINDS else K.static_default_model(kind, tier)
    return make_client(kind, model, base_url=config.base_url or None)


class ModelRouter:
    def __init__(self, *, enabled: bool = False, tiers: dict[str, TierConfig] | None = None,
                 client_factory: Callable[[TierConfig], ProviderClient] = _client,
                 classifier: Callable[[str], Awaitable[str]] | None = None,
                 classifier_enabled: bool = False, plan_limit: int = 4):
        self.enabled = enabled
        self.tiers = {name: cfg if cfg.tier else replace(cfg, tier=name)
                      for name, cfg in (default_tiers() if tiers is None else tiers).items()}
        self.client_factory = client_factory
        self.plan_limit = plan_limit
        self.classifier = classifier or (self._classify if classifier_enabled else None)
        self._last_turn: tuple[str, str] | None = None

    async def _classify(self, text: str) -> str:
        client = await asyncio.to_thread(self.client_factory, self.tiers[LIGHT])
        answer = await client.generate(
            messages=[{"role": "user", "content": text}], max_tokens=16,
            system="Classify only. Output one label: light (simple answer), normal (desktop work), "
                   "hard (debugging/complex automation), very_hard_frontend (UI generation).")
        if client.protocol == "anthropic":
            return answer["content"][0]["text"].strip()
        return answer["choices"][0]["message"]["content"].strip()

    async def route(self, text: str, *, turn_id: str = "", attachments: bool = False,
                    tool_hints=(), previous_tier: str | None = None) -> RoutedTurn | None:
        if not self.enabled:
            return None
        started = time.monotonic()
        if text.startswith("--- [ATTACHED FILE"):
            attachments = True
            text = text.rpartition("\n\nUser Directive: ")[2]
        actions = None if attachments or len(text) > 2048 else plan_local(text)
        if actions and len(actions) >= 5:
            return RoutedTurn(self, HARD, "long_workflow", started)
        if actions or (not attachments and identity_reply(text, "en")):
            return RoutedTurn(self, LOCAL_INSTANT, "local_grammar", started, actions=actions)
        tier, reason = _heuristic(text, attachments, tuple(tool_hints), previous_tier)
        if reason == "uncertain" and self.classifier and LIGHT in self.tiers and self.tiers[LIGHT].enabled:
            if turn_id and self._last_turn and self._last_turn[0] == turn_id:
                tier = self._last_turn[1]
            else:
                try:
                    label = await asyncio.wait_for(self.classifier(text), 3)
                    if label in DEFAULT_MODELS:  # a classifier can never authorize local commands
                        tier = label
                except Exception:
                    pass  # retain conservative normal tier; never expose classifier errors
                if turn_id:
                    self._last_turn = (turn_id, tier)
            reason = "classifier"
        return RoutedTurn(self, tier, reason, started, escalated=reason == "user_reported_failure")


@dataclass
class RoutedTurn:
    router: ModelRouter
    tier: str
    reason: str
    started: float
    actions: list[LocalAction] | None = None
    escalated: bool = False
    errors: int = 0
    protocol: str = "openai"
    _selected: str = ""
    _failed: set[TierConfig] = field(default_factory=set)
    _announced: bool = False
    _friendly: ProviderError | None = None

    def _escalate(self, reason: str) -> None:
        if self.tier == NORMAL:
            self.tier, self.reason, self.escalated = HARD, reason, True
            self.started = time.monotonic()
            self._selected = ""

    def observe_tool(self, name: str, result, error: bool) -> None:
        data = result if isinstance(result, dict) else {}
        failed = error or bool(data.get("error")) or data.get("success") is False
        self.errors = self.errors + 1 if failed else 0
        if (data.get("verified") is False or data.get("verification_failed") is True
                or (failed and name.startswith(("verify", "validate", "check_", "run_tests")))):
            self._escalate("verification_failed")
        elif self.errors >= 3:
            self._escalate("three_tool_errors")

    def observe_plan(self, text: str, calls: list[dict]) -> None:
        count = max(len(calls), len(re.findall(r"(?m)^\s*(?:(?:step|bước) )?\d+[.):]", text.casefold())),
                    max(map(int, _STEPS.findall(text.casefold())), default=0))
        for call in calls:
            steps = call["args"].get("steps") or call["args"].get("plan")
            if isinstance(steps, list):
                count = max(count, len(steps))
        if count > self.router.plan_limit:
            self._escalate("long_plan")

    def event(self, model: str = "", provider: str = "local", tier: str = "", reason: str = "") -> RouterDecisionEvent:
        return RouterDecisionEvent(tier=tier or self.tier, model_id=model, provider=provider,
                                   reason=reason or self.reason, escalated=self.escalated,
                                   latency_ms=round(1000 * (time.monotonic() - self.started), 2))

    def _next(self) -> str:
        for name in (self.tier, NORMAL, HARD, LIGHT, VERY_HARD_FRONTEND):
            config = self.router.tiers.get(name)
            if config and config.enabled and config not in self._failed:
                return name
        return "legacy"

    async def generate(self, invoke, legacy_factory, publish) -> dict:
        """Only retry inference, never dispatch, approvals, or already-completed steps."""
        while True:
            target = self._next()
            legacy = target == "legacy"
            if legacy:
                client = await asyncio.to_thread(legacy_factory)
            else:
                client = await asyncio.to_thread(self.router.client_factory, self.router.tiers[target])
            self.protocol = client.protocol
            if target != self._selected:
                reason = self.reason if target == self.tier else ("provider_fallback" if self._failed else "tier_disabled")
                kind = getattr(client, "kind", None)
                label = kind if isinstance(kind, str) and kind else client.protocol
                await publish(self.event(client.model, "legacy" if legacy else label,
                                         self.tier if legacy else target, reason))
                self._selected = target
                if self.escalated and not self._announced:
                    self._announced = True
                    await publish(AgentThoughtEvent(thought=f"Escalated to hard ({self.reason.replace('_', ' ')}). "
                                                    f"Using {target}."))
            try:
                response = await invoke(client)
                if response.get("error"):
                    raise ProviderError("Provider returned an error.", retryable=retryable_error(response["error"]))
                return response
            except Exception as exc:
                status = getattr(exc, "status_code", None) or getattr(exc, "code", None)
                retryable = getattr(exc, "retryable", False) or retryable_error(f"{status} {exc}")
                if isinstance(exc, ProviderError) and exc.friendly:
                    self._friendly = exc   # vetted plain-English reason; shown if nothing else works
                if legacy or not retryable:
                    if self._friendly is not None:
                        f = self._friendly
                        raise ProviderError(f.friendly or str(f), code=f.code, friendly=f.friendly, fix=f.fix) from None
                    raise ProviderError("Provider request failed. Check router settings and availability.") from None
                self._failed.add(self.router.tiers[target])
                self.started = time.monotonic()



def messages_for(messages: list[dict], protocol: str) -> list[dict]:
    """Project mixed history at the wire boundary; don't mutate rollback checkpoints.

    Keep tool-use IDs, group parallel results and transport images as native blocks.
    Thinking blocks and provider-specific assistant metadata never cross protocols.
    """
    output: list[dict] = []
    for msg in messages:
        role, content = msg["role"], msg.get("content")
        blocks = content if isinstance(content, list) else []
        if protocol == "anthropic":
            if role == "tool":
                if not output or output[-1]["role"] != "user" or not isinstance(output[-1]["content"], list):
                    output.append({"role": "user", "content": []})
                output[-1]["content"].append({"type": "tool_result", "tool_use_id": msg["tool_call_id"], "content": content})
            elif role == "assistant" and (msg.get("tool_calls") or not blocks):
                converted = list(blocks) if blocks else ([{"type": "text", "text": content}] if content else [])
                for call in msg.get("tool_calls", []):
                    fn = call["function"]
                    converted.append({"type": "tool_use", "id": call["id"], "name": fn["name"],
                                      "input": json.loads(fn.get("arguments", "{}"))})
                output.append({"role": role, "content": converted})
            elif blocks and blocks[0].get("type") == "image_url":
                for block in blocks:
                    header, _, data = block["image_url"]["url"].partition(";base64,")
                    output[-1]["content"].append({"type": "image", "source": {
                        "type": "base64", "media_type": header.removeprefix("data:"), "data": data}})
            else:
                output.append(msg)
        elif role == "assistant" and blocks and not msg.get("tool_calls"):
            converted = {"role": role, "content": "".join(b["text"] for b in blocks if b.get("type") == "text")}
            calls = [{"type": "function", "id": b["id"], "function": {"name": b["name"],
                      "arguments": json.dumps(b.get("input", {}))}} for b in blocks if b.get("type") == "tool_use"]
            if calls:
                converted["tool_calls"] = calls
            output.append(converted)
        elif role == "user" and blocks and blocks[0].get("type") == "tool_result":
            images = []
            for block in blocks:
                result = block.get("content", "")
                if isinstance(result, list):
                    for image in (b["source"] for b in result if b.get("type") == "image"):
                        images.append({"type": "image_url", "image_url": {
                            "url": f"data:{image['media_type']};base64,{image['data']}"}})
                    result = "".join(b["text"] for b in result if b.get("type") == "text")
                output.append({"role": "tool", "tool_call_id": block["tool_use_id"], "content": result})
            if images:
                output.append({"role": "user", "content": images})
        else:
            output.append(msg)
    return output
