"""
Main SecurityGatekeeper interceptor for BroBuddy Core.
"""

from __future__ import annotations

import asyncio
import time
from typing import Any, Awaitable, Callable, Dict, Optional, Tuple
from brobuddy_core.guide import modes as _modes
from brobuddy_core.events import (EventBus, SecurityApprovalRequiredEvent, SecurityApprovalResolvedEvent,
                                  SecurityShieldEvent)
from brobuddy_core.pause import PauseController
from brobuddy_core.preview import PreviewController, is_acting
from brobuddy_core.screen import ScreenFrame, ScreenVisionPipeline
from brobuddy_core.security import approval_mode as _approval
from brobuddy_core.security import shield
from brobuddy_core.security.approvals import ApprovalDecisionType, ApprovalManager
from brobuddy_core.security.audit import AuditLogger
from brobuddy_core.security import keys as _keys
from brobuddy_core.security.frontmost import frontmost_bundle_id, is_own_app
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
        # Internal/test-only since approval modes (not user settings any more); they widen ``auto`` only.
        self.turbo_mode = turbo_mode
        self.auto_approve = auto_approve
        self.approval_mode = _approval.AUTO  # auto | safe | full (security/approval_mode.py)
        # Set by the tool registry on macOS: async (tool, args) -> what is really under a click, and
        # async () -> whether the focused field is private. Missing = unresolved (clicks ask).
        self.click_resolver: Optional[Callable[[str, Dict[str, Any]], Awaitable[Dict[str, Any]]]] = None
        self.focus_probe: Optional[Callable[[], Awaitable[Dict[str, Any]]]] = None
        # Preview mode hook (owned by the preview module): async (tool, args) -> True when the user okayed
        # the shown step. It can only add a step before normal policy; without it preview refuses acting tools.
        self.preview_handler: Optional[Callable[[str, Dict[str, Any]], Awaitable[bool]]] = None
        # "Show me first" (preview.py) and pause-on-user-input (pause.py). Preview mode itself is the
        # run mode (guide/modes.py); the hold happens below, after policy, only where nothing would ask.
        self.preview = PreviewController(event_bus)
        self.pause = PauseController(event_bus)
        self.preview_handler = self._preview_mode_ok

    def set_turbo_mode(self, enabled: bool) -> None:
        self.turbo_mode = bool(enabled)

    def set_auto_approve(self, enabled: bool) -> None:
        self.auto_approve = bool(enabled)

    def set_approval_mode(self, mode: str) -> None:
        self.approval_mode = _approval.normalize(mode)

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
        refused = await self._mode_refusal(tool_name, tool_args)
        if refused:
            self.audit.log(event_type="action_refused", tool_name=tool_name, details={"reason": refused},
                           severity="SAFE", decision="REFUSE_MODE", duration_ms=(time.time() - start_time) * 1000)
            return False, refused, tool_args
        acting = is_acting(tool_name)
        if acting:
            await self.pause.checkpoint()  # the user took over: wait (paused event) until they are quiet
        context: Dict[str, Any] = {}
        if tool_name in KEYSTROKE_TOOLS:
            context["frontmost"] = await asyncio.to_thread(frontmost_bundle_id)
            if acting and is_own_app(context["frontmost"]):
                # The user just talked to BroBuddy: the keys are meant for the app behind it, never BroBuddy.
                from brobuddy_core import self_aside
                context["frontmost"] = await self_aside.focus_behind() or context["frontmost"]
            if tool_name in ("press_key", "hotkey", "key_chord") and self._is_plain_return(tool_args):
                context["focused_field"] = await self._focus_info()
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

        if self.approval_mode != _approval.AUTO:
            verdict = _approval.decide(self.approval_mode, evaluation, acting, bool(escalation))
            if verdict == "refuse":
                self.audit.log(event_type="action_refused", tool_name=tool_name, details={"reason": "private field"},
                               severity=evaluation.severity.value, decision="REFUSE_PRIVATE",
                               duration_ms=(time.time() - start_time) * 1000)
                return False, _approval.MASKED_REFUSAL, tool_args
            if verdict == "preview":
                if await self._full_control_preview(tool_name, tool_args, evaluation) == "cancel":
                    return self._preview_cancelled(tool_name, tool_args, evaluation, start_time)
                verdict = "run"
            if verdict == "run":
                self.audit.log(event_type="action_auto_approved", tool_name=tool_name, details=tool_args,
                               severity=evaluation.severity.value,
                               decision="FULL_CONTROL" if self.approval_mode == _approval.FULL else "AUTO_APPROVE",
                               duration_ms=(time.time() - start_time) * 1000)
                return True, None, self._approved(run, tool_name, evaluation, tool_args)
            return await self._ask(run, tool_name, tool_args, evaluation, escalation, start_time,
                                   screen_frame, highlight_box)

        # 1. Safe Actions Auto-Pass
        if evaluation.severity == ActionSeverity.SAFE and not evaluation.requires_human:
            if acting and await self._preview_gate(tool_name, tool_args, evaluation) == "cancel":
                return self._preview_cancelled(tool_name, tool_args, evaluation, start_time)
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
        gate = "go"
        auto_runs = not must_ask and (self.auto_approve or (
            self.turbo_mode and evaluation.severity == ActionSeverity.DANGEROUS
            and not evaluation.is_sensitive and not evaluation.requires_masked_input))
        if auto_runs and acting:
            gate = await self._preview_gate(tool_name, tool_args, evaluation)
            if gate == "cancel":
                return self._preview_cancelled(tool_name, tool_args, evaluation, start_time)
        # gate == "ask": the preview got no answer, so nothing auto-runs; the normal approval card follows.
        if self.auto_approve and not must_ask and gate == "go":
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
            and gate == "go"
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

        return await self._ask(run, tool_name, tool_args, evaluation, escalation, start_time,
                               screen_frame, highlight_box)

    async def _ask(self, run, tool_name, tool_args, evaluation, escalation, start_time, screen_frame, highlight_box):
        """The approval card: wait for the person's decision."""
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

    async def _mode_refusal(self, tool_name: str, args: Dict[str, Any]) -> Optional[str]:
        """Guide/preview allowlist: a refusal text, or None to continue with normal policy. Never prompts."""
        mode = _modes.current_mode()
        if _modes.allowed(mode, tool_name):
            return None
        if mode == _modes.PREVIEW and self.preview_handler is not None:
            try:
                if await self.preview_handler(tool_name, dict(args)):
                    return None  # okayed preview: normal policy and approvals still apply
            except asyncio.CancelledError:
                raise
            except Exception:
                pass  # fail closed
        return _modes.refusal(mode)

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

    async def _focus_info(self) -> Dict[str, Any]:
        """The focused field's role and labels (never its value); {} when unknown. Time-bounded."""
        if self.focus_probe is None:
            return {}
        try:
            result = await asyncio.wait_for(self.focus_probe(), FOCUS_PROBE_TIMEOUT)
        except asyncio.CancelledError:
            raise
        except Exception:
            return {}
        return result if isinstance(result, dict) else {}

    async def _focused_field_is_sensitive(self) -> bool:
        return bool((await self._focus_info()).get("sensitive"))

    @staticmethod
    def _is_plain_return(args: Dict[str, Any]) -> bool:
        mods, key = _keys.parse_chord(args)
        return _keys.is_return(key) and not mods

    # ------------------------------------------------------------------ preview ("show me first")

    async def _preview_mode_ok(self, tool_name: str, args: Dict[str, Any]) -> bool:
        """Preview mode lets acting tools reach normal policy; the hold itself happens in _preview_gate."""
        return True

    async def _preview_gate(self, tool_name: str, args: Dict[str, Any], evaluation: PolicyEvaluation) -> str:
        """Show an acting step that would run without a prompt. "go", "cancel", or "ask" (no answer on
        something that is not SAFE: it must go through the approval card instead of auto-running)."""
        preview_mode = _modes.current_mode() == _modes.PREVIEW
        try:
            outcome = await self.preview.preview(tool_name, args, hold=preview_mode,
                                                 app=_frontmost_name(evaluation.frontmost))
        except asyncio.CancelledError:
            raise
        except Exception:
            outcome = "timeout" if preview_mode else "skipped"
        if outcome == "cancel":
            return "cancel"
        if outcome == "timeout" and evaluation.severity != ActionSeverity.SAFE:
            return "ask"
        return "go"

    async def _full_control_preview(self, tool_name: str, args: Dict[str, Any], evaluation: PolicyEvaluation) -> str:
        """Full Control: the step shows for 3 s (louder when it can't be undone). "cancel" or "go"."""
        try:
            outcome = await self.preview.preview(tool_name, args, hold=True, hold_ms=_approval.FULL_CONTROL_HOLD_MS,
                                                 loud=_approval.is_loud(evaluation),
                                                 app=_frontmost_name(evaluation.frontmost))
        except asyncio.CancelledError:
            raise
        except Exception:
            return "cancel"  # fail closed: nothing was shown, so nothing runs
        return "cancel" if outcome == "cancel" else "go"

    def _preview_cancelled(self, tool_name: str, args: Dict[str, Any], evaluation: PolicyEvaluation,
                           start_time: float) -> Tuple[bool, Optional[str], Dict[str, Any]]:
        self.audit.log(event_type="action_cancelled_in_preview", tool_name=tool_name, details={"reason": "user cancelled"},
                       severity=evaluation.severity.value, decision="CANCEL",
                       duration_ms=(time.time() - start_time) * 1000)
        return False, "The user cancelled this action when it was shown first. Do not retry it; ask what they want instead.", args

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


def _frontmost_name(bundle: Optional[str]) -> str:
    if not bundle:
        return ""
    from brobuddy_core.security.frontmost import app_name
    name = app_name(bundle)
    return "" if name == "an unknown app" else name
