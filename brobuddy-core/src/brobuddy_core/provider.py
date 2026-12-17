"""Validated provider transport shared by chat and explicit Settings probes.

No redirects, verified TLS, bounded responses, and deliberately opaque failures.
"""
from __future__ import annotations

import asyncio
import ipaddress
import json
import re
import threading
import urllib.error
import urllib.parse
import urllib.request
from typing import Any, Callable, Optional

_MAX_RESPONSE = 4 * 1024 * 1024


class ProviderError(RuntimeError):
    """A failed provider call.

    `code` is a short machine label (not_signed_in, not_installed, rate_limited, ...).
    `friendly`/`fix` are vetted, secret-free sentences meant for the user; adapters set them,
    raw upstream text never goes into either.
    """

    def __init__(self, message: str, *, retryable: bool = False, code: str | None = None,
                 friendly: str | None = None, fix: str | None = None):
        super().__init__(message)
        self.retryable = retryable
        self.code = code
        self.friendly = friendly
        self.fix = fix


# Gateways also send these conditions as HTTP 400/403 or SSE errors. Keep only
# the classification bit, not messages which may contain account information.
_RETRY = re.compile(r"\b(?:429|402|404)\b|insufficient[_ -](?:quota|credits?)|credits?[_ -](?:required|exhausted|balance)|rate[_ -]limit|model[_ -]not[_ -]found", re.I)


def retryable_error(detail: object) -> bool:
    return bool(_RETRY.search(str(detail)[:2048]))


def is_loopback(host: str | None) -> bool:
    if host == "localhost":
        return True
    try:
        return ipaddress.ip_address(host or "").is_loopback
    except ValueError:
        return False


def validate_base_url(value: str) -> str:
    try:
        if not isinstance(value, str) or len(value) > 2048:
            raise ValueError
        if re.search(r"[\s\\\x00-\x1f\x7f]", value) or "%" in value:
            raise ValueError
        url = urllib.parse.urlsplit(value)
        if (url.scheme not in {"https", "http"} or not url.hostname
                or url.username is not None or url.password is not None
                or url.query or url.fragment or url.port == 0):
            raise ValueError
        if url.scheme == "http" and not is_loopback(url.hostname):
            raise ValueError
        # Reject ambiguous host spellings and dot path segments.
        if not re.fullmatch(r"[A-Za-z0-9.:-]+", url.hostname):
            raise ValueError
        if any(part in {".", ".."} for part in url.path.split("/")):
            raise ValueError
        return urllib.parse.urlunsplit((url.scheme, url.netloc.lower(), url.path.rstrip("/"), "", ""))
    except (ValueError, TypeError):
        raise ValueError("Use an HTTPS provider URL, or HTTP on explicit loopback, without credentials, query or fragment.") from None


def provider_origin(url: str) -> tuple[str, str, int]:
    parsed = urllib.parse.urlsplit(validate_base_url(url))
    return parsed.scheme, parsed.hostname or "", parsed.port or (443 if parsed.scheme == "https" else 80)


def _read_json(response) -> dict:
    raw = response.read(_MAX_RESPONSE + 1)
    if len(raw) > _MAX_RESPONSE:
        raise ProviderError("Provider response too large.")
    data = json.loads(raw)
    if not isinstance(data, dict):
        raise ProviderError("Invalid provider response.")
    return data


class _StreamAccumulator:
    """Rebuilds the non-streaming response dict from OpenAI or Anthropic SSE chunks."""

    def __init__(self, protocol: str) -> None:
        self.protocol = protocol
        self.text: list[str] = []
        self.finish_reason: Optional[str] = None
        self.calls: dict[int, dict] = {}       # OpenAI tool calls by index
        self.blocks: dict[int, dict] = {}      # Anthropic content blocks by index
        self.partial: dict[int, list[str]] = {}
        self.message: dict = {}
        self.tool_started = False

    def feed(self, chunk: Any) -> tuple[str, bool]:
        """Return (text delta, whether a tool call started with this chunk)."""
        if not isinstance(chunk, dict):
            return "", False
        before = self.tool_started
        text = self._feed_anthropic(chunk) if self.protocol == "anthropic" else self._feed_openai(chunk)
        return text, self.tool_started and not before

    def _feed_openai(self, chunk: dict) -> str:
        if isinstance(chunk.get("error"), dict):
            raise ProviderError("Provider request failed.", retryable=retryable_error(chunk["error"]))
        choices = chunk.get("choices")
        if not isinstance(choices, list) or not choices or not isinstance(choices[0], dict):
            return ""
        choice = choices[0]
        if choice.get("finish_reason"):
            self.finish_reason = choice["finish_reason"]
        delta = choice.get("delta") if isinstance(choice.get("delta"), dict) else {}
        for call in delta.get("tool_calls") or []:
            if not isinstance(call, dict):
                continue
            self.tool_started = True
            slot = self.calls.setdefault(int(call.get("index", len(self.calls)) or 0),
                                         {"id": "", "type": "function", "function": {"name": "", "arguments": ""}})
            if call.get("id"):
                slot["id"] = call["id"]
            fn = call.get("function") if isinstance(call.get("function"), dict) else {}
            if fn.get("name"):
                slot["function"]["name"] += fn["name"]
            if isinstance(fn.get("arguments"), str):
                slot["function"]["arguments"] += fn["arguments"]
        content = delta.get("content")
        if isinstance(content, str) and content:
            self.text.append(content)
            return content
        return ""

    def _feed_anthropic(self, chunk: dict) -> str:
        kind = chunk.get("type")
        if kind == "error":
            raise ProviderError("Provider request failed.", retryable=retryable_error(chunk.get("error")))
        if kind == "message_start" and isinstance(chunk.get("message"), dict):
            self.message = {k: v for k, v in chunk["message"].items() if k not in ("content", "usage")}
        elif kind == "content_block_start" and isinstance(chunk.get("content_block"), dict):
            block = dict(chunk["content_block"])
            if block.get("type") == "tool_use":
                self.tool_started = True
            self.blocks[int(chunk.get("index", len(self.blocks)) or 0)] = block
        elif kind == "content_block_delta" and isinstance(chunk.get("delta"), dict):
            index = int(chunk.get("index", 0) or 0)
            delta = chunk["delta"]
            block = self.blocks.setdefault(index, {"type": "text", "text": ""})
            if delta.get("type") == "text_delta" and isinstance(delta.get("text"), str):
                block["text"] = block.get("text", "") + delta["text"]
                return delta["text"]
            if delta.get("type") == "input_json_delta" and isinstance(delta.get("partial_json"), str):
                self.partial.setdefault(index, []).append(delta["partial_json"])
        elif kind == "message_delta" and isinstance(chunk.get("delta"), dict):
            if chunk["delta"].get("stop_reason"):
                self.finish_reason = chunk["delta"]["stop_reason"]
        return ""

    def result(self) -> dict:
        if self.protocol == "anthropic":
            blocks = []
            for index in sorted(self.blocks):
                block = self.blocks[index]
                if block.get("type") == "tool_use":
                    raw = "".join(self.partial.get(index, []))
                    try:
                        block["input"] = json.loads(raw) if raw else (block.get("input") or {})
                    except ValueError:
                        block["input"] = None  # rejected later as invalid tool arguments
                    blocks.append(block)
                elif block.get("type") == "text":
                    blocks.append({"type": "text", "text": block.get("text", "")})
                # Thinking blocks are not replayed: they need signatures this client does not keep.
            return {**self.message, "role": "assistant", "content": blocks, "stop_reason": self.finish_reason}
        message: dict[str, Any] = {"role": "assistant", "content": "".join(self.text) or None}
        if self.calls:
            message["tool_calls"] = [self.calls[i] for i in sorted(self.calls)]
        return {"choices": [{"index": 0, "message": message, "finish_reason": self.finish_reason}]}


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class ProviderClient:
    kind: str | None = None  # provider kind (claude_cli, ollama, ...) when built by the router
    _failure_message = "Provider request failed. Check the URL, credentials, model and server availability."

    def __init__(self, base_url: str, protocol: str, model: str, api_key: str = "", timeout: float = 30):
        self.base_url = validate_base_url(base_url)
        if protocol not in {"openai", "anthropic"}:
            raise ValueError("Unsupported provider protocol.")
        self.protocol = protocol
        self.model = model
        self.api_key = api_key
        self.timeout = max(1, min(timeout, 180))

    async def request(self, method: str, path: str, payload: dict | None = None) -> dict:
        try:
            return await asyncio.wait_for(
                asyncio.to_thread(self._request_sync, method, path, payload), self.timeout + 1
            )
        except ProviderError:
            raise
        except Exception:
            raise ProviderError("Provider request failed. Check the URL, credentials, model and server availability.") from None

    def _open(self, method: str, path: str, payload: dict | None, accept: str = "application/json"):
        headers = {"Content-Type": "application/json", "Accept": accept}
        if self.protocol == "anthropic":
            headers["anthropic-version"] = "2023-06-01"
            if self.api_key:
                headers["x-api-key"] = self.api_key
        elif self.api_key:
            headers["Authorization"] = f"Bearer {self.api_key}"
        request = urllib.request.Request(
            self.base_url + path, headers=headers, method=method,
            data=json.dumps(payload).encode() if payload is not None else None,
        )
        # Disable environment proxies, too: credentials go only to the explicitly saved endpoint.
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), _NoRedirect())
        try:
            return opener.open(request, timeout=self.timeout)
        except urllib.error.HTTPError as exc:
            code = ""
            retryable = False
            try:
                raw = exc.read(2048).decode("utf-8", "replace")
                retryable = retryable_error(raw)
                body = json.loads(raw)
                err = body.get("error") if isinstance(body, dict) else None
                candidate = err.get("code") if isinstance(err, dict) else None
                if isinstance(candidate, str) and re.fullmatch(r"[A-Za-z0-9_]{1,64}", candidate):
                    code = candidate
            except Exception:
                code = ""
            detail = f"Provider HTTP {exc.code}"
            if code:
                detail += f" ({code})"
            raise ProviderError(detail + ".", retryable=retryable) from None

    def _request_sync(self, method: str, path: str, payload: dict | None) -> dict:
        with self._open(method, path, payload) as response:
            if response.status != 200:
                raise ProviderError("Provider request failed.")
            return _read_json(response)

    def _chat_payload(self, messages: list, system: str, tools: list | None, max_tokens: int) -> tuple[str, dict]:
        payload: dict[str, Any] = {"model": self.model}
        if self.protocol == "anthropic":
            path = "/messages"
            payload.update(system=system, messages=messages, max_tokens=max_tokens)
        else:
            path = "/chat/completions"
            payload.update(messages=[{"role": "system", "content": system}] + messages, max_tokens=max_tokens)
        if tools:
            payload["tools"] = tools
        return path, payload

    async def generate(self, messages: list, system: str, tools: list | None = None, max_tokens: int = 4096) -> dict:
        path, payload = self._chat_payload(messages, system, tools, max_tokens)
        return await self.request("POST", path, payload)

    async def generate_stream(self, messages: list, system: str, tools: list | None = None,
                              max_tokens: int = 4096, on_text: Optional[Callable[[str], None]] = None,
                              on_tool: Optional[Callable[[], None]] = None) -> dict:
        """Like generate(), but streams: on_text gets each text delta and on_tool fires once a
        tool call starts. Returns the same response dict generate() returns. A provider that
        ignores "stream" and answers with plain JSON still works (no deltas are reported)."""
        path, payload = self._chat_payload(messages, system, tools, max_tokens)
        payload["stream"] = True
        loop = asyncio.get_running_loop()
        queue: asyncio.Queue = asyncio.Queue()
        stop = threading.Event()

        def put(item) -> None:
            loop.call_soon_threadsafe(queue.put_nowait, item)

        def worker() -> None:
            try:
                with self._open("POST", path, payload, accept="text/event-stream") as response:
                    if response.status != 200:
                        raise ProviderError("Provider request failed.")
                    if "text/event-stream" not in (response.headers.get("Content-Type") or ""):
                        put(("json", _read_json(response)))
                        return
                    total = 0
                    for raw in response:
                        if stop.is_set():
                            return
                        total += len(raw)
                        if total > _MAX_RESPONSE:
                            raise ProviderError("Provider response too large.")
                        line = raw.decode("utf-8", "replace").strip()
                        if not line.startswith("data:"):
                            continue
                        data = line[5:].strip()
                        if data == "[DONE]":
                            break
                        try:
                            put(("event", json.loads(data)))
                        except ValueError:
                            continue
                put(("done", None))
            except BaseException as exc:  # noqa: BLE001 - re-raised opaquely on the loop side
                put(("error", exc))

        reader = loop.run_in_executor(None, worker)
        stream = _StreamAccumulator(self.protocol)
        try:
            while True:
                # Idle timeout: a stream may run long, but each chunk must arrive in time.
                kind, value = await asyncio.wait_for(queue.get(), self.timeout + 1)
                if kind == "json":
                    return value
                if kind == "done":
                    return stream.result()
                if kind == "error":
                    if isinstance(value, ProviderError):
                        raise value
                    raise ProviderError(self._failure_message)
                text, tool_started = stream.feed(value)
                if text and on_text is not None:
                    on_text(text)
                if tool_started and on_tool is not None:
                    on_tool()
        except (ProviderError, asyncio.CancelledError):
            raise
        except Exception:
            raise ProviderError(self._failure_message) from None
        finally:
            stop.set()
            reader.add_done_callback(lambda f: f.exception() if not f.cancelled() else None)

    async def models(self) -> list[dict[str, str]]:
        data = await self.request("GET", "/models")
        entries = data.get("data")
        if not isinstance(entries, list):
            raise ProviderError("Model discovery is unavailable. Enter a model ID manually.")
        return [{"id": entry["id"], "name": str(entry.get("display_name") or entry.get("name") or entry["id"])}
                for entry in entries if isinstance(entry, dict) and isinstance(entry.get("id"), str)]

    async def test(self) -> bool:
        data = await self.generate(
            [{"role": "user", "content": "Reply with the word OK."}],
            "You are a helpful assistant.", max_tokens=32,
        )
        try:
            if self.protocol == "anthropic":
                return any(block.get("type") == "text" and bool(block.get("text", "").strip()) for block in data["content"])
            return bool(data["choices"][0]["message"]["content"].strip())
        except (KeyError, TypeError, IndexError, AttributeError):
            return False
