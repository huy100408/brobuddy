"""
Discord status notifier: sends an online embed on start and a heartbeat embed
every 15 minutes via the configured webhook. Failures are logged, never raised.
"""

from __future__ import annotations

import asyncio
import json
import logging
import os
import time
import urllib.request
from pathlib import Path
from typing import Any, Optional
from brobuddy_core.branding import data_dir, env

logger = logging.getLogger("brobuddy.server.discord")

HEARTBEAT_INTERVAL_SECONDS = 900  # 15 minutes
WEBHOOK_FILE = (data_dir() / "discord_webhook").resolve()
WEBHOOK_PREFIX = "https://discord.com/api/webhooks/"


def _mask_url(url: str) -> str:
    if not url:
        return "***"
    return "***" + url[-6:]


def resolve_webhook_url(explicit: Optional[str] = None) -> str:
    """Resolve the webhook URL from explicit value, env var, or file."""
    candidates = [explicit, env("DISCORD_WEBHOOK")]
    for c in candidates:
        if c and c.strip():
            url = c.strip()
            if url.startswith(WEBHOOK_PREFIX):
                return url
            logger.warning("Discord webhook has unexpected prefix; ignoring value.")
    try:
        if WEBHOOK_FILE.exists():
            url = WEBHOOK_FILE.read_text("utf-8").strip()
            if url.startswith(WEBHOOK_PREFIX):
                return url
            logger.warning("Discord webhook file has unexpected prefix; ignoring.")
    except Exception as e:
        logger.debug(f"Could not read discord webhook file: {e}")
    return ""


class DiscordNotifier:
    """Posts online + periodic heartbeat embeds to a Discord webhook."""

    def __init__(self, server_state: Any, webhook_source: Optional[str] = None) -> None:
        self.state = server_state
        self.webhook_url = resolve_webhook_url(webhook_source)
        self._task: Optional[asyncio.Task] = None
        self._running = False

    @property
    def configured(self) -> bool:
        return bool(self.webhook_url)

    def _post(self, payload: dict) -> None:
        if not self.webhook_url:
            return
        try:
            data = json.dumps(payload).encode("utf-8")
            req = urllib.request.Request(
                self.webhook_url,
                data=data,
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with urllib.request.urlopen(req, timeout=10) as resp:
                resp.read()
        except Exception as e:
            logger.warning(f"Discord webhook post failed ({_mask_url(self.webhook_url)}): {e}")

    def _metrics_embed(self, title: str) -> dict:
        try:
            m = self.state.get_system_metrics()
        except Exception:
            m = {}
        return {
            "embeds": [{
                "title": title,
                "color": 0x2ECC71,
                "fields": [
                    {"name": "status", "value": str(m.get("status", "online")), "inline": True},
                    {"name": "uptime", "value": f"{m.get('uptime_seconds', 0)}s", "inline": True},
                    {"name": "screen clients", "value": str(m.get("screen_clients", 0)), "inline": True},
                    {"name": "agent clients", "value": str(m.get("agent_clients", 0)), "inline": True},
                    {"name": "pending approvals", "value": str(m.get("pending_approvals", 0)), "inline": True},
                ],
                "timestamp": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            }]
        }

    async def send_text(self, title: str, text: str) -> bool:
        """Post one briefing/alert embed; False when no webhook is configured."""
        if not self.configured:
            return False
        payload = {"embeds": [{"title": title[:250], "description": text[:4000], "color": 0x3498DB,
                               "timestamp": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}]}
        await asyncio.get_running_loop().run_in_executor(None, self._post, payload)
        return True

    async def start(self) -> None:
        if self._running:
            return
        if not self.configured:
            logger.info("Discord notifier not configured; skipping.")
            return
        self._running = True
        loop = asyncio.get_running_loop()
        await loop.run_in_executor(None, self._post, self._metrics_embed("BroBuddy server online"))
        logger.info(f"Discord notifier started ({_mask_url(self.webhook_url)}).")
        self._task = asyncio.create_task(self._heartbeat_loop())

    async def _heartbeat_loop(self) -> None:
        try:
            while self._running:
                await asyncio.sleep(HEARTBEAT_INTERVAL_SECONDS)
                if not self._running:
                    break
                loop = asyncio.get_running_loop()
                await loop.run_in_executor(
                    None, self._post, self._metrics_embed("BroBuddy heartbeat")
                )
        except asyncio.CancelledError:
            pass

    async def stop(self) -> None:
        self._running = False
        if self._task:
            self._task.cancel()
            try:
                await self._task
            except asyncio.CancelledError:
                pass
            self._task = None
        logger.info("Discord notifier stopped.")
