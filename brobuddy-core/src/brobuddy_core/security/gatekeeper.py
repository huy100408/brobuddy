"""
Main SecurityGatekeeper interceptor for BroBuddy Core.
"""

from __future__ import annotations

import asyncio
import time
from typing import Any, Awaitable, Callable, Dict, Optional, Tuple
from brobuddy_core.events import (EventBus, SecurityApprovalRequiredEvent, SecurityApprovalResolvedEvent,
                                  SecurityShieldEvent)
from brobuddy_core.screen import ScreenFrame, ScreenVisionPipeline
from brobuddy_core.security import shield
from brobuddy_core.security.approvals import ApprovalDecisionType, ApprovalManager
from brobuddy_core.security.audit import AuditLogger
from brobuddy_core.security.frontmost import frontmost_bundle_id
from brobuddy_core.security.policy import (CLICK_GATE_ARG, CLICK_TOOLS, KEYSTROKE_TOOLS, TEXT_TYPING_TOOLS,
                                           ActionSeverity, PolicyEvaluation, SecurityPolicy)

# Reserved argument the gatekeeper sets on approved keystroke calls; a model-supplied value is dropped.
FRONTMOST_ARG = "_frontmost_at_approval"
CLICK_RESOLVE_TIMEOUT = 5.0  # seconds for the whole on-screen control lookup; slower means "unresolved"
FOCUS_PROBE_TIMEOUT = 1.5


class SecurityGatekeeper:
    """
    Mandatory Human-in-the-Loop (HITL) gatekeeper.
    Every side-effecting OS tool action must pass through verify_action() before execution;
    code-execution tools additionally need the one-shot ticket verify_action issues on approval.
    """

    def __init__(
        self,
        policy: SecurityPolicy,
        approvals: ApprovalManager,
        audit: AuditLogger,
        event_bus: EventBus,
        screen_pipeline: Optional[ScreenVisionPipeline] = None,
        turbo_mode: bool = False,
        auto_approve: bool = False,
    ) -> None:
        self.policy = policy
        self.approvals = approvals
        self.audit = audit
        self.event_bus = event_bus
        self.screen_pipeline = screen_pipeline
        # Safe Turbo Mode: auto-approve DANGEROUS non-sensitive actions. CRITICAL and
        # requires_human evaluations always pause for a person; no flag here changes that.
        # (Whether an action is rated CRITICAL is heuristic, see security/policy.py.)
        self.turbo_mode = turbo_mode
        self.auto_approve = auto_approve
        # Set by the tool registry on macOS: async (tool, args) -> what is really under a click, and
        # async () -> whether the focused field is private. Missing = unresolved (clicks ask).
        self.click_resolver: Optional[Callable[[str, Dict[str, Any]], Awaitable[Dict[str, Any]]]] = None
        self.focus_probe: Optional[Callable[[], Awaitable[Dict[str, Any]]]] = None

    def set_turbo_mode(self, enabled: bool) -> None:
        self.turbo_mode = bool(enabled)

    def set_auto_approve(self, enabled: bool) -> None:
        self.auto_approve = bool(enabled)

    async def verify_action(
        self,
        tool_name: str,
        tool_args: Dict[str, Any],
        screen_frame: Optional[ScreenFrame] = None,
        highlight_box: Optional[Dict[str, int]] = None,
    ) -> Tuple[bool, Optional[str], Dict[str, Any]]:
        """
        Intercept a proposed tool action before execution.
        Returns (is_approved, rejection_reason_or_none, resolved_tool_args).
        """
        start_time = time.time()
        tool_args = dict(tool_args or {})
        tool_args.pop(FRONTMOST_ARG, None)  # only the gatekeeper may set it
        tool_args.pop(CLICK_GATE_ARG, None)
        context: Dict[str, Any] = {}
        if tool_name in KEYSTROKE_TOOLS:
            context["frontmost"] = await asyncio.to_thread(frontmost_bundle_id)
            if tool_name in TEXT_TYPING_TOOLS:
                context["focused_sensitive"] = await self._focused_field_is_sensitive()
        if tool_name in CLICK_TOOLS and not (tool_name == "click_element" and tool_args.get("macro_action")):
            context["click_target"] = await self._resolve_click(tool_name, tool_args)
        evaluation = self.policy.evaluate(tool_name, tool_args, context=context)
        run = shield.current_run()
        evaluation, escalation = shield.apply_run_rules(run, tool_name, evaluation)
        if escalation:
            await self._shield_event(run, tool_name, escalation, evaluation.severity.value)

        if evaluation.blocked:
            self.audit.log(event_type="action_refused", tool_name=tool_name, details={"reason": evaluation.reason},
                           severity=evaluation.severity.value, decision="REFUSE",
                           duration_ms=(time.time() - start_time) * 1000)
            await self._shield_event(run, tool_name, evaluation.reason, evaluation.severity.value)
            return False, evaluation.reason, tool_args

        must_ask = evaluation.severity == ActionSeverity.CRITICAL or evaluation.requires_human

        # 1. Safe Actions Auto-Pass
        if evaluation.severity == ActionSeverity.SAFE and not evaluation.requires_human:
            self.audit.log(
                event_type="action_auto_approved",
                tool_name=tool_name,
                details=tool_args,
                severity=evaluation.severity.value,
                decision="AUTO_APPROVE",
                duration_ms=(time.time() - start_time) * 1000,
            )
            return True, None, self._approved(run, tool_name, evaluation, tool_args)

        # CRITICAL and requires_human actions always need a person, including in autonomous mode.
        if self.auto_approve and not must_ask:
            self.audit.log(
                event_type="action_auto_approved",
                tool_name=tool_name,
                details=tool_args,
                severity=evaluation.severity.value,
                decision="AUTONOMOUS_AUTO_APPROVE",
                duration_ms=(time.time() - start_time) * 1000,
            )
            return True, None, self._approved(run, tool_name, evaluation, tool_args)

        # 1b. Safe Turbo Mode: DANGEROUS but non-sensitive actions auto-run
        # with an audit trail (HUD shows a non-blocking banner). CRITICAL and
        # requires_human are NEVER auto-approved here — they fall through to the
        # mandatory human pause below regardless of turbo_mode.
        if (
            self.turbo_mode
            and not must_ask
            and evaluation.severity == ActionSeverity.DANGEROUS
            and not evaluation.is_sensitive
            and not evaluation.requires_masked_input
        ):
            self.audit.log(
                event_type="action_turbo_approved",
                tool_name=tool_name,
                details=tool_args,
                severity=evaluation.severity.value,
                decision="TURBO_AUTO_APPROVE",
                duration_ms=(time.time() - start_time) * 1000,
            )
            return True, None, self._approved(run, tool_name, evaluation, tool_args)

        # 2. Extract screen context if target box provided
        screen_crop_b64: Optional[str] = None
        if screen_frame is not None and highlight_box is not None and self.screen_pipeline is not None:
            try:
                screen_crop_b64 = self.screen_pipeline.crop_region_base64(screen_frame, highlight_box)
            except Exception:
                pass

        # 3. Create Approval Request
        req = await self.approvals.create_request(
            tool_name=tool_name,
            tool_args=tool_args,
            severity=evaluation.severity.value,
            reason=evaluation.reason,
            requires_masked_input=evaluation.requires_masked_input,
            screen_crop_base64=screen_crop_b64,
            highlight_box=highlight_box,
        )

        try:
            # Include publication in cancellation cleanup: a command may be replaced
            # while its approval dialog is still being sent to clients.
            await self.event_bus.publish(SecurityApprovalRequiredEvent(
                request_id=req.request_id, tool_name=tool_name, tool_args=tool_args,
                severity=evaluation.severity.value, reason=evaluation.reason,
                highlight_box=highlight_box, screen_snapshot_base64=screen_crop_b64,
                requires_masked_input=evaluation.requires_masked_input,
                risk_category=evaluation.risk_category,
            ))
            decision = await self.approvals.wait_for_decision(req.request_id)
        except asyncio.CancelledError:
            await self.approvals.cancel_request(req.request_id)
            stopped = self.approvals.was_stopped(req.request_id)  # the stop button denied it, then cancelled us
            await self.event_bus.publish(SecurityApprovalResolvedEvent(
                request_id=req.request_id, decision="DENY",
                reason="stopped by you" if stopped else "Task cancelled before approval.",
            ))
            raise
        duration_ms = (time.time() - start_time) * 1000

        # 6. Process Outcome
        resolved_args = dict(tool_args)

        if decision.decision == ApprovalDecisionType.APPROVE:
            self.audit.log(
                event_type="action_approved_by_human",
                tool_name=tool_name,
                details=tool_args,
                severity=evaluation.severity.value,
                decision="APPROVE",
                duration_ms=duration_ms,
            )
            await self.event_bus.publish(
                SecurityApprovalResolvedEvent(
                    request_id=req.request_id,
                    decision="APPROVE",
                    reason=decision.user_note,
                )
            )
            return True, None, self._approved(run, tool_name, evaluation, resolved_args)

        elif decision.decision == ApprovalDecisionType.SECURE_INPUT:
            # Inject masked secret into appropriate input argument out-of-band
            secret_val = decision.secret or ""
            if "text" in resolved_args:
                resolved_args["text"] = secret_val
            elif "content" in resolved_args:
                resolved_args["content"] = secret_val
            elif "password" in resolved_args:
                resolved_args["password"] = secret_val

            self.audit.log(
                event_type="action_secret_injected_by_human",
                tool_name=tool_name,
                details={"masked_injection": True},
                severity=evaluation.severity.value,
                decision="SECURE_INPUT",
                duration_ms=duration_ms,
            )
            await self.event_bus.publish(
                SecurityApprovalResolvedEvent(
                    request_id=req.request_id,
                    decision="SECURE_INPUT",
                    reason="Secret provided out-of-band by human.",
                )
            )
            return True, None, self._approved(run, tool_name, evaluation, resolved_args)

        else:
            reason = decision.user_note or "User denied action via Security Gatekeeper."
            self.audit.log(
                event_type="action_denied_by_human",
                tool_name=tool_name,
                details={"reason": reason},
                severity=evaluation.severity.value,
                decision="DENY",
                duration_ms=duration_ms,
            )
            await self.event_bus.publish(
                SecurityApprovalResolvedEvent(
                    request_id=req.request_id,
                    decision="DENY",
                    reason=reason,
                )
            )
            if run is not None and run.tainted and not escalation:
                await self._shield_event(run, tool_name, f"Denied after untrusted content entered the run: {reason}",
                                         evaluation.severity.value)
            return False, reason, tool_args

    async def _resolve_click(self, tool_name: str, args: Dict[str, Any]) -> Dict[str, Any]:
        """What is really on screen under this click, time-bounded. Any failure is "unresolved"."""
        unresolved: Dict[str, Any] = {"status": "error", "resolved": False}
        if self.click_resolver is None:
            return unresolved
        try:
            target = await asyncio.wait_for(self.click_resolver(tool_name, dict(args)), CLICK_RESOLVE_TIMEOUT)
        except asyncio.CancelledError:
            raise
        except Exception:  # timeout, missing Accessibility permission, AX hang: fail closed
            return unresolved
        return target if isinstance(target, dict) else unresolved

    async def _focused_field_is_sensitive(self) -> bool:
        if self.focus_probe is None:
            return False
        try:
            result = await asyncio.wait_for(self.focus_probe(), FOCUS_PROBE_TIMEOUT)
        except asyncio.CancelledError:
            raise
        except Exception:
            return False
        return bool(isinstance(result, dict) and result.get("sensitive"))

    def _approved(self, run: Optional[shield.RunSecurityContext], tool_name: str,
                  evaluation: PolicyEvaluation, args: Dict[str, Any]) -> Dict[str, Any]:
        """Bookkeeping for a call that is about to run: taint, approval ticket, focus snapshot."""
        shield.note_approved(run, tool_name, evaluation)
        if tool_name in KEYSTROKE_TOOLS:
            args = {**args, FRONTMOST_ARG: evaluation.frontmost or ""}
        if tool_name in CLICK_TOOLS:
            # The tool re-checks the control right before clicking and refuses if it got worse.
            args = {**args, CLICK_GATE_ARG: int(evaluation.click_level)}
        shield.issue_ticket(tool_name, args)
        return args

    async def _shield_event(self, run: Optional[shield.RunSecurityContext], tool_name: str, reason: str,
                            severity: str) -> None:
        """Count a blocked/escalated injection, persist it, and tell the clients."""
        run_id = run.run_id if run is not None else ""
        total = await asyncio.to_thread(shield.record_event, run_id, tool_name, reason, severity)
        self.audit.log(event_type="security_shield", tool_name=tool_name, details={"reason": reason},
                       severity=severity, decision="ESCALATE")
        event = SecurityShieldEvent(tool=tool_name, reason=reason, blocked_injections=total)
        event.run_id = run_id
        await self.event_bus.publish(event)
