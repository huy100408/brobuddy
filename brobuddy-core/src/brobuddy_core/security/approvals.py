"""
Human-in-the-Loop (HITL) approval request manager for BroBuddy Core.
"""

from __future__ import annotations

import asyncio
import time
import uuid
from dataclasses import dataclass, field
from typing import Any, Dict, List, Optional


class ApprovalDecisionType:
    APPROVE = "APPROVE"
    DENY = "DENY"
    SECURE_INPUT = "SECURE_INPUT"


@dataclass
class ApprovalDecision:
    decision: str  # "APPROVE", "DENY", "SECURE_INPUT"
    secret: Optional[str] = None
    user_note: Optional[str] = None
    decided_at: float = field(default_factory=time.time)


@dataclass
class ApprovalRequest:
    request_id: str
    tool_name: str
    tool_args: Dict[str, Any]
    severity: str
    reason: str
    requires_masked_input: bool = False
    screen_crop_base64: Optional[str] = None
    highlight_box: Optional[Dict[str, int]] = None
    created_at: float = field(default_factory=time.time)
    future: asyncio.Future[ApprovalDecision] = field(default_factory=asyncio.Future)


class ApprovalManager:
    """Tracks and coordinates active human approval requests across mobile and CLI."""

    def __init__(self, default_timeout: int = 120) -> None:
        self.default_timeout = default_timeout
        self._pending: Dict[str, ApprovalRequest] = {}
        self._stopped: List[str] = []  # ids denied by stop-everything (so a cancelled waiter says why)
        self._lock = asyncio.Lock()

    async def create_request(
        self,
        tool_name: str,
        tool_args: Dict[str, Any],
        severity: str,
        reason: str,
        requires_masked_input: bool = False,
        screen_crop_base64: Optional[str] = None,
        highlight_box: Optional[Dict[str, int]] = None,
    ) -> ApprovalRequest:
        """Create and register a new approval request."""
        async with self._lock:
            req_id = f"req_{uuid.uuid4().hex[:12]}"
            loop = asyncio.get_running_loop()
            req = ApprovalRequest(
                request_id=req_id,
                tool_name=tool_name,
                tool_args=tool_args,
                severity=severity,
                reason=reason,
                requires_masked_input=requires_masked_input,
                screen_crop_base64=screen_crop_base64,
                highlight_box=highlight_box,
                future=loop.create_future(),
            )
            self._pending[req_id] = req
            return req

    async def wait_for_decision(self, request_id: str, timeout: Optional[int] = None) -> ApprovalDecision:
        """Wait for the user to resolve the request via terminal or iOS companion app."""
        req = self._pending.get(request_id)
        if not req:
            raise KeyError(f"No pending approval request with ID '{request_id}'")

        timeout_duration = timeout or self.default_timeout
        try:
            decision = await asyncio.wait_for(req.future, timeout=timeout_duration)
            return decision
        except asyncio.TimeoutError:
            decision = ApprovalDecision(
                decision=ApprovalDecisionType.DENY,
                user_note=f"Approval request timed out after {timeout_duration}s without user confirmation.",
            )
            return decision
        finally:
            async with self._lock:
                self._pending.pop(request_id, None)

    async def cancel_request(self, request_id: str) -> bool:
        """Remove an abandoned task's request without ever approving its action.
        True when the request was still pending (nobody had resolved or removed it)."""
        async with self._lock:
            request = self._pending.pop(request_id, None)
            if request and not request.future.done():
                request.future.cancel()
            return request is not None

    async def deny_all(self, reason: str = "stopped by you") -> List[str]:
        """Panic stop: DENY every pending request now. Returns the ids that were denied."""
        async with self._lock:
            denied = [rid for rid, req in self._pending.items() if not req.future.done()]
            for rid in denied:
                req = self._pending.pop(rid)
                req.future.set_result(ApprovalDecision(decision=ApprovalDecisionType.DENY, user_note=reason))
            self._stopped = (self._stopped + denied)[-256:]
            return denied

    def was_stopped(self, request_id: str) -> bool:
        """True when stop-everything denied this request (the waiting task may have been cancelled too)."""
        return request_id in self._stopped

    async def resolve_request(
        self,
        request_id: str,
        decision: str,
        secret: Optional[str] = None,
        secret_value: Optional[str] = None,
        user_note: Optional[str] = None,
    ) -> bool:
        """Resolve a pending request with a user decision."""
        actual_secret = secret or secret_value
        async with self._lock:
            req = self._pending.get(request_id)
            if not req or req.future.done():
                return False

            outcome = ApprovalDecision(decision=decision, secret=actual_secret, user_note=user_note)
            req.future.set_result(outcome)
            return True

    def list_pending(self) -> List[ApprovalRequest]:
        """Return all active requests currently awaiting human review."""
        return list(self._pending.values())

    def get_pending_requests(self) -> List[ApprovalRequest]:
        """Alias for list_pending."""
        return self.list_pending()
