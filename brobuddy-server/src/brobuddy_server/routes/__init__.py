"""
Route registrations for BroBuddy Server.
"""

from __future__ import annotations

from fastapi import APIRouter
from brobuddy_server.routes.agent import router as agent_router
from brobuddy_server.routes.auth import router as auth_router
from brobuddy_server.routes.doctor import router as doctor_router
from brobuddy_server.routes.health import router as health_router
from brobuddy_server.routes.hud import router as hud_router
from brobuddy_server.routes.integrations import router as integrations_router
from brobuddy_server.routes.memory import router as memory_router
from brobuddy_server.routes.macros import router as macros_router
from brobuddy_server.routes.pairing import router as pairing_router
from brobuddy_server.routes.permissions import router as permissions_router
from brobuddy_server.routes.privacy import router as privacy_router
from brobuddy_server.routes.screen import router as screen_router
from brobuddy_server.routes.security import router as security_router
from brobuddy_server.routes.router import router as model_router
from brobuddy_server.routes.settings import briefing_router
from brobuddy_server.routes.settings import router as settings_router
from brobuddy_server.routes.voice import router as voice_router
from brobuddy_server.routes.walkthroughs import router as walkthroughs_router

api_router = APIRouter()
api_router.include_router(health_router)
api_router.include_router(hud_router)
api_router.include_router(integrations_router)
api_router.include_router(memory_router)
api_router.include_router(privacy_router)
api_router.include_router(macros_router)
api_router.include_router(auth_router)
api_router.include_router(pairing_router)
api_router.include_router(permissions_router)
api_router.include_router(screen_router)
api_router.include_router(agent_router)
api_router.include_router(security_router)
api_router.include_router(settings_router)
api_router.include_router(model_router)
api_router.include_router(briefing_router)
api_router.include_router(voice_router)
api_router.include_router(walkthroughs_router)
api_router.include_router(doctor_router)

from brobuddy_server.routes.ambient import router as ambient_router
from brobuddy_server.routes.knowledge import router as knowledge_router
api_router.include_router(ambient_router)
api_router.include_router(knowledge_router)

from brobuddy_server.routes.reminders import router as reminders_router
api_router.include_router(reminders_router)

from brobuddy_server.routes.usage import router as usage_router
api_router.include_router(usage_router)

__all__ = ["api_router"]
