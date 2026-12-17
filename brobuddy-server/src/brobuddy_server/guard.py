"""Network gate for every HTTP request and WebSocket upgrade.

Runs before routing and before CORS:
- Peers other than this computer are refused unless the user turned remote access on.
- Host must name this computer (anti DNS-rebinding): localhost, 127.0.0.1 or ::1, plus
  this machine's own LAN/Tailscale addresses, its hostname and *.ts.net only while
  remote access is on.
- A browser Origin, when sent, must be the page's own origin or an exact allowed one.
  WebSockets with a foreign Origin are closed with 1008 before they are accepted.
"""

from __future__ import annotations

import ipaddress
import re
import socket
import time
from typing import Iterable, Mapping, Optional

from starlette.responses import JSONResponse

from brobuddy_server.config import is_loopback_host

FORWARDING_HEADERS = ("forwarded", "x-forwarded-for", "x-forwarded-proto", "x-real-ip")

_ADDRESS_TTL = 30.0
_MISS_REFRESH_INTERVAL = 5.0
_addresses: list[str] = []
_addresses_at = 0.0


def _route_source(target: str) -> Optional[str]:
    # A UDP connect only picks a route; nothing is sent.
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect((target, 80))
            return s.getsockname()[0]
    except OSError:
        return None


def local_addresses(refresh: bool = False) -> list[str]:
    """This computer's reachable IPv4 addresses: default route LAN IP and Tailscale IP.

    ponytail: only the default-route and Tailscale (100.100.100.100 route) interfaces are
    found; add getifaddrs-style enumeration if users need a secondary NIC.
    """
    global _addresses, _addresses_at
    now = time.monotonic()
    if refresh or now - _addresses_at > _ADDRESS_TTL:
        found: list[str] = []
        for target in ("8.8.8.8", "100.100.100.100"):
            ip = _route_source(target)
            if ip and ip not in found and not ipaddress.ip_address(ip).is_loopback \
                    and not ipaddress.ip_address(ip).is_unspecified:
                found.append(ip)
        _addresses, _addresses_at = found, now
    return list(_addresses)


def _own_names() -> set[str]:
    name = socket.gethostname().lower().rstrip(".")
    short = name.split(".", 1)[0]
    return {name, short + ".local"}


def hostname_of(host_header: str) -> str:
    value = (host_header or "").strip().lower()
    if value.startswith("["):
        end = value.find("]")
        return value[1:end] if end > 0 else ""
    if value.count(":") == 1:
        value = value.split(":", 1)[0]
    return value.rstrip(".")


_HOST_CHARS = re.compile(r"[A-Za-z0-9.\-:\[\]]+")


def host_allowed(host_header: str, remote_enabled: bool) -> bool:
    if not _HOST_CHARS.fullmatch(host_header or ""):
        return False
    name = hostname_of(host_header)
    if not name:
        return False
    if is_loopback_host(name):
        return True
    if not remote_enabled:
        return False
    if name.endswith(".ts.net") or name in _own_names():
        return True
    if name in local_addresses():
        return True
    # A new address (network change): refresh at most every few seconds.
    if time.monotonic() - _addresses_at > _MISS_REFRESH_INTERVAL:
        return name in local_addresses(refresh=True)
    return False


def is_local_peer(client: Optional[Iterable], headers: Mapping[str, str]) -> bool:
    """True only for a direct connection from this computer (no proxy in between)."""
    if any(h in headers for h in FORWARDING_HEADERS):
        return False
    host = (list(client)[0] if client else "") or ""
    try:
        return ipaddress.ip_address(host).is_loopback
    except ValueError:
        return False


def allowed_origins(port: int, extra: Iterable[str] = ()) -> list[str]:
    base = [f"http://127.0.0.1:{port}", f"http://localhost:{port}"]
    return base + [o.rstrip("/").lower() for o in extra if o and o != "*" and o.rstrip("/").lower() not in base]


def origin_allowed(origin: str, scheme: str, host_header: str, allowed: Iterable[str]) -> bool:
    origin = origin.strip().rstrip("/").lower()
    page_scheme = "https" if scheme in ("https", "wss") else "http"
    if host_header and origin == f"{page_scheme}://{host_header.strip().lower()}":
        return True  # same origin; Host was already checked
    return origin in allowed


class RequestGuard:
    """Pure ASGI middleware, so it also sees WebSocket upgrades."""

    def __init__(self, app, server_state) -> None:
        self.app = app
        self.state = server_state

    def remote_enabled(self) -> bool:
        settings = getattr(self.state, "provider_settings", None)
        return bool(getattr(settings, "remote_access_enabled", False))

    def check(self, scope) -> Optional[str]:
        headers = {k.decode("latin-1").lower(): v.decode("latin-1") for k, v in scope.get("headers") or []}
        remote = self.remote_enabled()
        if not remote and not is_local_peer(scope.get("client"), headers):
            return "Remote access is turned off on this computer."
        host = headers.get("host", "")
        if not host_allowed(host, remote):
            return "Unknown host name."
        origin = headers.get("origin")
        if origin is not None:
            server = self.state.config.server
            if not origin_allowed(origin, scope.get("scheme", "http"), host,
                                  allowed_origins(server.port, server.cors_origins)):
                return "Origin not allowed."
        return None

    async def __call__(self, scope, receive, send) -> None:
        if scope["type"] not in ("http", "websocket"):
            await self.app(scope, receive, send)
            return
        reason = self.check(scope)
        if reason is None and scope["type"] == "websocket":
            await self._guard_socket(scope, receive, send)
        elif reason is None:
            await self.app(scope, receive, send)
        elif scope["type"] == "websocket":
            await send({"type": "websocket.close", "code": 1008, "reason": reason})
        else:
            await JSONResponse({"detail": reason}, status_code=403)(scope, receive, send)

    async def _guard_socket(self, scope, receive, send) -> None:
        """Recheck paired sockets on each frame, including outbound screen/agent data.

        Handshake auth alone would let an already-connected phone keep controlling
        the computer after revocation, expiry or turning remote access off.
        """
        from starlette.requests import HTTPConnection
        from starlette.websockets import WebSocketDisconnect
        from brobuddy_server.auth import DEVICE, authenticate

        conn = HTTPConnection(scope)
        local = is_local_peer(scope.get("client"), conn.headers)
        closed = False

        async def authorized() -> bool:
            nonlocal closed
            if closed:
                return False
            if (local or self.remote_enabled()) and (
                getattr(conn.state, "auth_kind", None) != DEVICE or authenticate(conn, websocket=True)[0] == DEVICE
            ):
                return True
            closed = True
            await send({"type": "websocket.close", "code": 4401, "reason": "Pairing no longer valid"})
            return False

        async def guarded_receive():
            message = await receive()
            if message["type"] == "websocket.receive" and not await authorized():
                return {"type": "websocket.disconnect", "code": 4401}
            return message

        async def guarded_send(message):
            if message["type"] == "websocket.send" and not await authorized():
                raise WebSocketDisconnect(4401)
            await send(message)

        await self.app(scope, guarded_receive, guarded_send)
