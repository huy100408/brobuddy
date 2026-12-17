"""
BroBuddy Communication Server (brobuddy-server)
FastAPI and WebSockets communication server connecting macOS agent core to the iOS companion app.
"""

from __future__ import annotations

from brobuddy_server.app import create_app
from brobuddy_server.config import ServerConfig

__all__ = ["create_app", "ServerConfig"]
