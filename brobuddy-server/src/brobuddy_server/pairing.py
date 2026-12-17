"""
Pairing for the BroBuddy iPhone app.

- A 6-digit code is created on request (GET /api/pairing/code), lives 10 minutes and
  works once. Each IP gets 5 wrong guesses per 10 minutes, then a 10-minute lockout;
  10 wrong guesses in total burn the current code. An attacker therefore gets at most
  10 guesses per code the owner shows, so guessing is infeasible.
- A redeemed code becomes a revocable device token (stored only as SHA-256) valid for
  30 days. Devices can be listed and revoked.
"""

from __future__ import annotations

import hashlib
import hmac
import json
import logging
import os
import secrets
import time
from pathlib import Path
from typing import Dict, List, Optional, Tuple
from brobuddy_core.branding import data_dir

logger = logging.getLogger("brobuddy.server.pairing")

CODE_TTL_SECONDS = 10 * 60
TOKEN_TTL_SECONDS = 30 * 24 * 3600
MAX_FAILED_PER_IP = 5
FAIL_WINDOW_SECONDS = 10 * 60
LOCKOUT_SECONDS = 10 * 60
MAX_FAILED_PER_CODE = 10

PAIRING_FILE = (data_dir() / "pairing.json").resolve()

OK = "ok"
INVALID = "invalid"
LOCKED = "locked"


def _hash(token: str) -> str:
    return hashlib.sha256(token.strip().encode()).hexdigest()


class PairingManager:
    """Issues single-use pairing codes and manages paired device tokens."""

    def __init__(self, store_path: Optional[Path] = None) -> None:
        self.store_path = Path(store_path) if store_path else PAIRING_FILE
        self._code: str = ""
        self._code_expires_at: float = 0.0
        self._code_failures = 0
        self._tokens: Dict[str, dict] = {}  # sha256(token) -> {id, device_name, created_at, expires_at}
        self._failures: Dict[str, List[float]] = {}  # ip -> failure timestamps
        self._lockouts: Dict[str, float] = {}  # ip -> lockout_until
        self._load()

    # -- persistence ------------------------------------------------------
    def _load(self) -> None:
        try:
            if self.store_path.exists():
                data = json.loads(self.store_path.read_text("utf-8"))
                self._code = str(data.get("code", ""))
                self._code_expires_at = float(data.get("expires_at", 0))
                tokens = data.get("tokens", {})
                if isinstance(tokens, dict):
                    self._tokens = {k: v for k, v in tokens.items() if isinstance(v, dict)}
        except Exception as e:
            logger.warning(f"Could not load pairing store, starting fresh ({type(e).__name__})")
            self._code, self._tokens = "", {}
        # Old stores: give every device an id for list/revoke; drop codes from the 30-day scheme.
        for meta in self._tokens.values():
            meta.setdefault("id", secrets.token_hex(8))
            meta.setdefault("created_at", 0)
        if self._code_expires_at - time.time() > CODE_TTL_SECONDS:
            self._code, self._code_expires_at = "", 0.0
        self.prune_expired()
        self._save()

    def _save(self) -> None:
        try:
            self.store_path.parent.mkdir(parents=True, exist_ok=True)
            payload = {"code": self._code, "expires_at": self._code_expires_at, "tokens": self._tokens}
            fd = os.open(self.store_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as handle:
                json.dump(payload, handle, indent=2)
            os.chmod(self.store_path, 0o600)
        except Exception as e:
            logger.warning(f"Could not persist pairing store ({type(e).__name__})")

    def _new_code(self) -> None:
        self._code = f"{secrets.randbelow(1_000_000):06d}"
        self._code_expires_at = time.time() + CODE_TTL_SECONDS
        self._code_failures = 0
        self._save()
        logger.info("New pairing code issued (valid 10 minutes, single use)")

    def _clear_code(self) -> None:
        self._code, self._code_expires_at, self._code_failures = "", 0.0, 0
        self._save()

    def _code_live(self) -> bool:
        return bool(self._code) and time.time() < self._code_expires_at

    # -- codes ---------------------------------------------------------------
    @property
    def code(self) -> str:
        """The live code, creating one when none is active (owner-initiated only)."""
        if not self._code_live():
            self._new_code()
        return self._code

    @property
    def code_expires_at(self) -> float:
        return self._code_expires_at

    def rotate_code(self) -> Tuple[str, float]:
        """Create a fresh pairing code; the old code becomes invalid immediately."""
        self._new_code()
        return self._code, self._code_expires_at

    def _locked(self, ip: str, now: float) -> bool:
        if now < self._lockouts.get(ip, 0):
            return True
        self._failures[ip] = [t for t in self._failures.get(ip, []) if t >= now - FAIL_WINDOW_SECONDS]
        return False

    def _record_failure(self, ip: str, now: float) -> None:
        attempts = self._failures.setdefault(ip, [])
        attempts.append(now)
        if len(attempts) >= MAX_FAILED_PER_IP:
            self._lockouts[ip] = now + LOCKOUT_SECONDS
            self._failures[ip] = []
            logger.warning("Pairing: too many wrong codes from one address; locked for 10 minutes")
        if self._code_live():
            self._code_failures += 1
            if self._code_failures >= MAX_FAILED_PER_CODE:
                logger.warning("Pairing: too many wrong codes; the current code was cancelled")
                self._clear_code()

    def redeem_status(self, code: str, device_name: str, ip: str = "unknown") -> Tuple[str, Optional[Tuple[str, float]]]:
        """Returns (OK, (device_token, expires_at)), (INVALID, None) or (LOCKED, None)."""
        now = time.time()
        if self._locked(ip, now):
            return LOCKED, None
        candidate = (code or "").strip()
        if not self._code_live() or not candidate or not hmac.compare_digest(candidate.encode(), self._code.encode()):
            self._record_failure(ip, now)
            logger.info("Failed pairing attempt")
            return INVALID, None
        self._code, self._code_expires_at, self._code_failures = "", 0.0, 0  # single use
        token = secrets.token_urlsafe(32)
        expires_at = now + TOKEN_TTL_SECONDS
        self._tokens[_hash(token)] = {
            "id": secrets.token_hex(8),
            "device_name": (device_name or "unknown device").strip()[:120] or "unknown device",
            "created_at": now,
            "expires_at": expires_at,
        }
        self._save()
        logger.info("Paired a new device")
        return OK, (token, expires_at)

    def redeem(self, code: str, device_name: str, ip: str = "unknown") -> Optional[Tuple[str, float]]:
        """Verify a pairing code; on success return (device_token, expires_at)."""
        return self.redeem_status(code, device_name, ip)[1]

    # -- device tokens --------------------------------------------------------
    def prune_expired(self) -> None:
        now = time.time()
        before = len(self._tokens)
        self._tokens = {h: m for h, m in self._tokens.items() if float(m.get("expires_at", 0)) > now}
        if len(self._tokens) != before:
            self._save()

    def verify_device_token(self, token: Optional[str]) -> bool:
        """Check a device token (hash + expiry). Never logs the token itself."""
        if not token:
            return False
        token_hash = _hash(token)
        meta = self._tokens.get(token_hash)
        if not meta:
            return False
        if time.time() >= float(meta.get("expires_at", 0)):
            self._tokens.pop(token_hash, None)
            self._save()
            return False
        return True

    def devices(self) -> List[dict]:
        self.prune_expired()
        return sorted(({"id": m["id"], "device_name": m.get("device_name", ""),
                        "created_at": m.get("created_at", 0), "expires_at": m.get("expires_at", 0)}
                       for m in self._tokens.values()), key=lambda d: d["created_at"])

    def revoke(self, device_id: str) -> bool:
        for token_hash, meta in list(self._tokens.items()):
            if hmac.compare_digest(str(meta.get("id", "")).encode(), (device_id or "").encode()):
                del self._tokens[token_hash]
                self._save()
                logger.info("Revoked a paired device")
                return True
        return False
