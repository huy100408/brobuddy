"""
FastAPI application factory and lifecycle orchestrator for BroBuddy Server.
"""

from __future__ import annotations

import logging
from contextlib import asynccontextmanager
from typing import Optional
from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware

from brobuddy_server.config import ServerConfig
from brobuddy_server.guard import RequestGuard, allowed_origins
from brobuddy_server.routes import api_router
from brobuddy_server.state import ServerState

logger = logging.getLogger("brobuddy.server")


@asynccontextmanager
async def lifespan(app: FastAPI):
    """Application lifespan context manager for startup and graceful shutdown."""
    state: ServerState = app.state.server_state
    logger.info("Initializing BroBuddy Server subsystems...")
    await state.start()
    try:
        yield
    finally:
        logger.info("Shutting down BroBuddy Server subsystems...")
        await state.shutdown()


def create_app(config: Optional[ServerConfig] = None) -> FastAPI:
    """Create and configure the FastAPI application."""
    cfg = config or ServerConfig.load()
    server_state = ServerState(config=cfg)

    app = FastAPI(
        title="BroBuddy Communication Server",
        description="Real-time screen streaming and bidirectional control server for BroBuddy macOS and iOS",
        version="0.1.0",
        lifespan=lifespan,
    )

    # Attach singleton state
    app.state.server_state = server_state

    # CORS for an exact list only: this computer's own HUD origins plus configured ones.
    app.add_middleware(
        CORSMiddleware,
        allow_origins=allowed_origins(cfg.server.port, cfg.server.cors_origins),
        allow_credentials=True,
        allow_methods=["*"],
        allow_headers=["*"],
    )
    # Added last, so it runs first: peer, Host and Origin checks on HTTP and WebSockets.
    app.add_middleware(RequestGuard, server_state=server_state)

    # Register all API and WebSocket endpoints
    app.include_router(api_router)

    return app
