"""
Tool registry and declaration manager for BroBuddy Core.
"""

from __future__ import annotations

import inspect
from dataclasses import dataclass
from typing import Any, Callable, Coroutine, Dict, List, Optional


@dataclass
class ToolDefinition:
    name: str
    description: str
    parameters: Dict[str, Any]
    handler: Callable[..., Coroutine[Any, Any, Any]]


class ToolRegistry:
    """Central registry of OS automation and agent execution tools."""

    def __init__(self) -> None:
        self._tools: Dict[str, ToolDefinition] = {}

    def register(
        self,
        name: str,
        description: str,
        parameters: Dict[str, Any],
    ) -> Callable[[Callable[..., Coroutine[Any, Any, Any]]], Callable[..., Coroutine[Any, Any, Any]]]:
        """Decorator to register a tool handler with parameter schema."""
        def decorator(func: Callable[..., Coroutine[Any, Any, Any]]) -> Callable[..., Coroutine[Any, Any, Any]]:
            self._tools[name] = ToolDefinition(
                name=name,
                description=description,
                parameters=parameters,
                handler=func,
            )
            return func
        return decorator

    def get_tool(self, name: str) -> Optional[ToolDefinition]:
        return self._tools.get(name)

    def list_tools(self) -> List[ToolDefinition]:
        return list(self._tools.values())

    def get_openai_schemas(self) -> List[Dict[str, Any]]:
        """Export tool definitions in OpenAI function call format."""
        return [
            {
                "type": "function",
                "function": {
                    "name": tool.name,
                    "description": tool.description,
                    "parameters": tool.parameters,
                },
            }
            for tool in self._tools.values()
        ]

    def get_anthropic_schemas(self) -> List[Dict[str, Any]]:
        """Export tool definitions in Anthropic Messages API format."""
        return [
            {
                "name": tool.name,
                "description": tool.description,
                "input_schema": tool.parameters,
            }
            for tool in self._tools.values()
        ]

    async def execute(self, name: str, args: Dict[str, Any], extra: Optional[Dict[str, Any]] = None) -> Any:
        """Dispatch and execute a registered tool.

        `extra` carries server-side injected kwargs (e.g. streaming callbacks)
        that never come from the LLM. Unknown LLM args are filtered against
        the handler signature so a single stray key cannot crash execution.
        """
        tool = self._tools.get(name)
        if not tool:
            raise KeyError(f"Tool '{name}' is not registered.")
        from brobuddy_core.security import shield
        # Choke point: shell-capable tools run only with the one-shot ticket that
        # SecurityGatekeeper.verify_action issues for exactly these arguments.
        if shield.needs_ticket(name) and not shield.consume_ticket(name, dict(args or {})):
            raise PermissionError(f"'{name}' was not approved by the Security Gatekeeper; refusing to run it.")
        merged: Dict[str, Any] = dict(args or {})
        if extra:
            merged.update(extra)
        try:
            sig = inspect.signature(tool.handler)
            params = sig.parameters
            if not any(p.kind == inspect.Parameter.VAR_KEYWORD for p in params.values()):
                merged = {k: v for k, v in merged.items() if k in params}
        except (TypeError, ValueError):
            pass
        result = await tool.handler(**merged)
        from brobuddy_core.knowledge import note_tool_result
        note_tool_result(name, args or {}, result)
        return result
