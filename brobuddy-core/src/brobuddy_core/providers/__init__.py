"""AI providers for the local desktop: official CLIs, local servers and own API keys."""
from brobuddy_core.providers import kinds
from brobuddy_core.providers.factory import make_client

__all__ = ["kinds", "make_client"]
