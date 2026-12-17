"""
Background daemon and lifecycle coordinator for BroBuddy Core.
"""

from __future__ import annotations

import asyncio
import getpass
import signal
import sys
from typing import Optional
from brobuddy_core.agent import BroBuddyAgent
from brobuddy_core.config import BroBuddyCoreConfig, load_config
from brobuddy_core.events import (
    BaseEvent,
    EventBus,
    SecurityApprovalRequiredEvent,
    SecurityApprovalResolvedEvent,
)
from brobuddy_core.screen import ScreenVisionPipeline
from brobuddy_core.security.approvals import ApprovalDecisionType, ApprovalManager
from brobuddy_core.security.audit import AuditLogger
from brobuddy_core.security.gatekeeper import SecurityGatekeeper
from brobuddy_core.security.policy import SecurityPolicy
from brobuddy_core.tools import create_default_registry
from brobuddy_core.voice.listener import VoiceListener
from brobuddy_core.voice.speech import GoogleSpeechSynthesizer


class BroBuddyDaemon:
    """Coordinates agent execution, screen streaming, voice listener, and terminal/remote HITL approvals."""

    def __init__(self, config: Optional[BroBuddyCoreConfig] = None) -> None:
        self.config = config or load_config()
        self.event_bus = EventBus()
        self.screen = ScreenVisionPipeline(capture_cursor=self.config.vision.capture_cursor)
        self.approvals = ApprovalManager(default_timeout=self.config.security.approval_timeout_seconds)
        self.audit = AuditLogger(log_path=self.config.resolved_audit_path())
        self.policy = SecurityPolicy(
            strict_mode=self.config.security.strict_mode,
            auto_approve_reads=self.config.security.auto_approve_reads,
        )
        self.gatekeeper = SecurityGatekeeper(
            policy=self.policy,
            approvals=self.approvals,
            audit=self.audit,
            event_bus=self.event_bus,
            screen_pipeline=self.screen,
            turbo_mode=self.config.security.turbo_mode,
            auto_approve=self.config.security.auto_approve,
        )
        self.tools = create_default_registry(self.gatekeeper, lambda: getattr(self.config, "computer_use_enabled", True)
                                             and not getattr(self.config, "safe_mode", False))
        self.speech = GoogleSpeechSynthesizer(
            language=self.config.voice.language,
            speed=self.config.voice.speed,
        )
        self.agent = BroBuddyAgent(
            config=self.config,
            tools=self.tools,
            gatekeeper=self.gatekeeper,
            screen=self.screen,
            speech=self.speech,
            event_bus=self.event_bus,
        )
        self.listener = VoiceListener(
            wake_words=self.config.voice.wake_words,
            on_command=self.agent.execute_task,
            language=self.config.voice.language,
        )
        self._running = False
        from brobuddy_core.ambient import AmbientService
        from brobuddy_core.mascot import MascotService
        self.ambient = AmbientService(self.event_bus, runner=self._ambient_action,
                                      language=lambda: self.config.voice.language)
        self.mascot = MascotService(self.event_bus)

        # Subscribe terminal approval prompt handler to Security Gatekeeper events
        self.event_bus.subscribe("security_approval_required", self._handle_terminal_approval)

    async def _ambient_action(self, action, suggestion):
        if not self.config.computer_use_enabled or self.config.safe_mode:
            raise PermissionError('Computer access is disabled or Safe Mode is on')
        from brobuddy_core.ambient import action_prompt
        result = await self.agent.execute_task(action_prompt(action), language=self.config.voice.language)
        return {'status': 'completed', 'id': suggestion.id, 'result': result}

    async def _handle_terminal_approval(self, event: BaseEvent) -> None:
        """Interactive terminal prompt when a sensitive action is intercepted."""
        if not isinstance(event, SecurityApprovalRequiredEvent):
            return

        print("\n" + "=" * 65)
        print("🚨 BROBUDDY SECURITY GATEKEEPER: APPROVAL REQUIRED")
        print("=" * 65)
        print(f"Request ID:  {event.request_id}")
        print(f"Severity:    {event.severity}")
        print(f"Tool Target: {event.tool_name}")
        print(f"Reason:      {event.reason}")
        print(f"Arguments:   {event.tool_args}")
        if event.requires_masked_input:
            print("⚠️  This action requires a sensitive credential or password.")
        print("-" * 65)

        loop = asyncio.get_running_loop()
        decision_choice, secret_val = await loop.run_in_executor(
            None, self._prompt_user_sync, event.requires_masked_input
        )

        await self.approvals.resolve_request(
            request_id=event.request_id,
            decision=decision_choice,
            secret=secret_val,
            user_note="Resolved via macOS terminal prompt",
        )

    def _prompt_user_sync(self, requires_masked_input: bool) -> tuple[str, Optional[str]]:
        """Synchronously prompt the terminal user for approval or masked secret."""
        if requires_masked_input:
            prompt_str = "Choose: [S]ecure Input Masked, [A]pprove As-Is, [D]eny > "
        else:
            prompt_str = "Choose: [A]pprove, [D]eny, [S]ecure Input > "

        try:
            choice = input(prompt_str).strip().lower()
            if choice.startswith("s"):
                secret = getpass.getpass("Enter secret string securely (input will not echo): ")
                return ApprovalDecisionType.SECURE_INPUT, secret
            elif choice.startswith("a"):
                return ApprovalDecisionType.APPROVE, None
            else:
                return ApprovalDecisionType.DENY, None
        except (EOFError, KeyboardInterrupt):
            return ApprovalDecisionType.DENY, None

    async def start(self) -> None:
        """Start the background daemon."""
        self._running = True
        print(f"BroBuddy Core daemon initialized.")
        print(f"Connecting to provider: {self.config.bridge.base_url} (Model: {self.config.bridge.model})")
        print(f"Audit log path:       {self.config.resolved_audit_path()}")

        # Verify permissions
        screen_ok = self.screen.check_permissions()
        if not screen_ok:
            print("⚠️  Notice: macOS Screen Recording permission is pending or restricted.")
            print("   Grant permission in System Settings -> Privacy & Security -> Screen Recording.")

        # Start microphone wake-word listener if enabled
        if self.config.voice.wake_word_enabled:
            asyncio.create_task(self.listener.start())

        # Directory watchers never capture the screen or execute a suggestion.
        await self.ambient.start()
        await self.mascot.start()
        try:
            while self._running:
                await asyncio.sleep(1.0)
        finally:
            await self.ambient.stop()
            await self.mascot.stop()

    def stop(self) -> None:
        """Shut down daemon gracefully."""
        self._running = False
        self.tools.macro_service.shutdown()
        self.listener.stop()
        print("BroBuddy Core daemon stopped.")
