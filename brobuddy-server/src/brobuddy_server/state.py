"""
Application state container and subsystem lifecycle manager for BroBuddy Server.
"""

from __future__ import annotations

from brobuddy_server.version import SERVER_VERSION

import asyncio
import logging
import platform
import sys
import time
from pathlib import Path
from typing import Any, Optional

from brobuddy_server.agent_channel.bridge import AgentEventBridge
from brobuddy_server.agent_channel.ws_agent import AgentWebSocketManager
from brobuddy_server.config import ServerConfig
from brobuddy_server.pairing import PairingManager
from brobuddy_server.settings import ProviderSettings
from brobuddy_server.streaming.input_handler import RemoteInputHandler
from brobuddy_server.streaming.screen_stream import ScreenBroadcaster

# Import brobuddy-core components
_core_src = Path(__file__).resolve().parent.parent.parent.parent / "brobuddy-core" / "src"
if str(_core_src) not in sys.path and _core_src.exists():
    sys.path.insert(0, str(_core_src))

from brobuddy_core.agent import BroBuddyAgent
from brobuddy_core.config import BroBuddyCoreConfig
from brobuddy_core.events import EventBus
from brobuddy_core.screen import ScreenVisionPipeline
from brobuddy_core.security.approvals import ApprovalManager
from brobuddy_core.security.audit import AuditLogger
from brobuddy_core.security.gatekeeper import SecurityGatekeeper
from brobuddy_core.security.policy import SecurityPolicy
from brobuddy_core.tools import create_default_registry
from brobuddy_core.tools.input import InputController
from brobuddy_core.voice.speech import GoogleSpeechSynthesizer
from brobuddy_core.branding import data_dir

logger = logging.getLogger("brobuddy.server.state")


class ServerState:
    """Singleton server state holding configurations, automation handles, and broadcasters."""

    def __init__(self, config: Optional[ServerConfig] = None) -> None:
        self.config = config or ServerConfig.load()
        self.start_time = time.time()

        # Core subsystems
        self.event_bus = EventBus()
        self.approvals = ApprovalManager(default_timeout=self.config.agent.approval_timeout_seconds)
        self.policy = SecurityPolicy(strict_mode=True, auto_approve_reads=True)
        self.audit = AuditLogger(log_path=(data_dir() / "audit.jsonl").resolve())
        self.gatekeeper = SecurityGatekeeper(
            policy=self.policy,
            approvals=self.approvals,
            audit=self.audit,
            event_bus=self.event_bus,
        )

        self.screen_pipeline = ScreenVisionPipeline(capture_cursor=self.config.screen.capture_cursor)
        self.gatekeeper.screen_pipeline = self.screen_pipeline
        self.input_controller = InputController()
        self.input_handler = RemoteInputHandler(self.input_controller)

        # Agent subsystem
        self.speech = GoogleSpeechSynthesizer(language=self.config.agent.tts_language)
        self.core_config = BroBuddyCoreConfig.load()
        self.tools = create_default_registry(self.gatekeeper, lambda: getattr(self.core_config, "computer_use_enabled", False)
                                             and not getattr(self.core_config, "safe_mode", False))
        self.agent = BroBuddyAgent(
            config=self.core_config,
            tools=self.tools,
            gatekeeper=self.gatekeeper,
            screen=self.screen_pipeline,
            speech=self.speech,
            event_bus=self.event_bus,
        )
        if sys.platform == "darwin":  # change-gated watcher for walkthroughs and "your click did nothing"
            from brobuddy_core.screen_watch import ScreenWatcher, mac_grab
            self.agent.screen_watcher = ScreenWatcher(mac_grab, bus=self.event_bus)
            self.agent.guide.backend.watcher = self.agent.screen_watcher  # reuse AX reads until the screen changes
            from brobuddy_core.fast_runtime import MacPerception  # wave 5 fast loop reads the real screen
            self.agent.fast.perception = MacPerception(self.agent.guide.backend)

        # Communication handlers
        self.screen_broadcaster = ScreenBroadcaster(
            screen_pipeline=self.screen_pipeline,
            settings=self.config.screen,
            input_handler=self.input_handler,
        )
        self.agent_ws_manager = AgentWebSocketManager(
            approval_manager=self.approvals,
            agent=self.agent,
            server_state=self,
        )
        self.event_bridge = AgentEventBridge(
            event_bus=self.event_bus,
            ws_manager=self.agent_ws_manager,
        )
        self.provider_settings = ProviderSettings(
            agent=self.agent,
            manager=self.agent_ws_manager,
        )
        self.pairing = PairingManager()
        self.discord: Any = None
        self.discord_bot: Any = None
        try:
            from brobuddy_server.discord import DiscordNotifier
            self.discord = DiscordNotifier(self)
        except Exception as e:
            logger.warning(f"Discord notifier unavailable: {e}")
        try:
            from brobuddy_server.discord_bot import DiscordVoiceBot
            self.discord_bot = DiscordVoiceBot(self)
        except Exception as e:
            logger.warning(f"Discord bot unavailable: {e}")
        from brobuddy_server.briefings import BriefingService
        self.briefings = BriefingService(self)
        from brobuddy_server.phase4 import Phase4Runtime
        self.phase4 = Phase4Runtime(self)
        from brobuddy_server.reminders_service import ReminderService
        self.reminders = ReminderService(self)

    async def start(self) -> None:
        """Start background services and screen broadcasting loop."""
        self.event_bridge.attach()
        await self.phase4.start()
        await self.provider_settings.router.discovery.refresh()
        await self.screen_broadcaster.start()
        # Prewarm Kokoro weights off the request path so the first
        # utterance doesn't pay model-load + graph-compile latency.
        try:
            prewarmed = await asyncio.wait_for(self.speech.preload(), timeout=300)
            logger.info(f"Kokoro TTS prewarm: {'ready' if prewarmed else 'unavailable (native fallback)'}")
        except Exception as e:
            logger.warning(f"Kokoro TTS prewarm skipped: {e}")
        # The local Vietnamese voice loads in the background: it takes a while on
        # first run (model download) and must never delay the server coming up.
        preload_vi = getattr(self.speech, "preload_vietnamese", None)
        if preload_vi is not None:
            async def _warm_vietnamese() -> None:
                ready = await preload_vi()
                logger.info(f"VieNeu Vietnamese voice: {'ready' if ready else 'unavailable (Fish/system fallback)'}")
            self._vietnamese_warmup = asyncio.create_task(_warm_vietnamese())
        try:
            if self.discord is not None:
                await self.discord.start()
        except Exception as e:
            logger.warning(f"Discord notifier failed to start: {e}")
        try:
            if self.discord_bot is not None:
                await self.discord_bot.start()
        except Exception as e:
            logger.warning(f"Discord bot failed to start: {e}")
        await self.briefings.start()
        await self.reminders.start()
        logger.info("ServerState subsystems successfully started.")

    async def shutdown(self) -> None:
        """Cleanly stop background loops and release resources."""
        await asyncio.to_thread(self.tools.macro_service.shutdown)
        await self.phase4.stop()
        await self.briefings.stop()
        await self.reminders.stop()
        try:
            if self.discord_bot is not None:
                await self.discord_bot.stop()
        except Exception as e:
            logger.warning(f"Discord bot failed to stop: {e}")
        try:
            if self.discord is not None:
                await self.discord.stop()
        except Exception as e:
            logger.warning(f"Discord notifier failed to stop: {e}")
        await self.agent_ws_manager._cancel_current()
        await self.screen_broadcaster.stop()
        try:
            warmup = getattr(self, "_vietnamese_warmup", None)
            if warmup is not None and not warmup.done():
                warmup.cancel()
            vieneu = getattr(self.speech, "vieneu", None)
            if vieneu is not None:
                await vieneu.close()  # never leave the voice worker running
        except Exception as e:
            logger.warning(f"Vietnamese voice failed to stop: {e}")
        logger.info("ServerState subsystems successfully shut down.")

    def get_system_metrics(self) -> dict:
        """Collect Mac hardware and operational metrics."""
        now = time.time()
        uptime_seconds = int(now - self.start_time)

        pending_count = len(self.approvals.get_pending_requests())
        return {
            "status": "online",
            "server_version": SERVER_VERSION,
            "version": SERVER_VERSION,
            "uptime_seconds": uptime_seconds,
            "os": platform.system(),
            "os_release": platform.release(),
            "architecture": platform.machine(),
            "screen_clients": self.screen_broadcaster.client_count,
            "agent_clients": self.agent_ws_manager.client_count,
            "pending_approvals": pending_count,
            "target_fps": self.config.screen.fps,
            "screen": {
                "width": self.screen_broadcaster.screen_size[0],
                "height": self.screen_broadcaster.screen_size[1],
                "target_fps": self.config.screen.fps,
                "current_fps": round(self.screen_broadcaster.current_fps, 1),
                "total_frames": self.screen_broadcaster.total_frames_captured,
                "dropped_frames": self.screen_broadcaster.total_frames_dropped,
            },
            "clients": {
                "screen_stream": self.screen_broadcaster.client_count,
                "agent_channel": self.agent_ws_manager.client_count,
            },
            "security": {
                "pending_approvals": pending_count,
            },
        }
