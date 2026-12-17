"""Prompt-injection shield: per-run taint tracking, the security-event log and approval tickets.

* A run becomes ``tainted`` once any untrusted content is ingested (web pages, search results,
  mail/Composio reads, screen/AX text, MCP results, subagent output, downloads). From then on every
  network-egress or code-execution tool needs a human (DANGEROUS + ``requires_human``), even in
  Turbo / auto-approve.
* A sensitive read (credential or private-data path) followed by egress in the same run is CRITICAL.
* Each escalation or tainted-run denial is a ``security_events`` row in ``~/.brobuddy/brobuddy.db``
  (stdlib sqlite3, WAL, 0600) and bumps ``blocked_injections``; ``stats()`` serves a later API route.
* Approval tickets: the gatekeeper issues a one-shot ticket for every approved code-execution
  call and ``ToolRegistry.execute`` refuses those tools without one, so nothing can run a shell
  without passing ``SecurityGatekeeper.verify_action``.
"""

from __future__ import annotations

import contextvars
import dataclasses
import hashlib
import json
import os
import sqlite3
import threading
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

from brobuddy_core.branding import data_dir
from brobuddy_core.security.policy import ActionSeverity, CODE_EXEC_TOOLS, NETWORK_EGRESS_TOOLS, PolicyEvaluation
from brobuddy_core.security.secrets import redact_text

LAST_EVENTS = 20


@dataclass
class RunSecurityContext:
    run_id: str
    tainted: bool = False
    taint_sources: List[str] = field(default_factory=list)
    sensitive_read: bool = False
    sensitive_sources: List[str] = field(default_factory=list)


_current: contextvars.ContextVar[Optional[RunSecurityContext]] = contextvars.ContextVar("brobuddy_run_security",
                                                                                         default=None)


def begin_run(run_id: str) -> contextvars.Token:
    """Start taint tracking for one agent run; pass the token to end_run()."""
    return _current.set(RunSecurityContext(run_id=run_id))


def end_run(token: contextvars.Token) -> None:
    _current.reset(token)


def current_run() -> Optional[RunSecurityContext]:
    return _current.get()


def apply_run_rules(run: Optional[RunSecurityContext], tool: str,
                    evaluation: PolicyEvaluation) -> Tuple[PolicyEvaluation, Optional[str]]:
    """Escalate egress after untrusted input or a sensitive read. -> (evaluation, escalation reason)."""
    if run is None or not evaluation.egress or evaluation.blocked:
        return evaluation, None
    if run.sensitive_read and evaluation.severity != ActionSeverity.CRITICAL:
        source = ", ".join(run.sensitive_sources[-3:])
        reason = (f"Sensitive data was read earlier in this run ({source}); "
                  f"sending anything out with '{tool}' could leak it")
        return dataclasses.replace(evaluation, severity=ActionSeverity.CRITICAL, is_sensitive=True,
                                   requires_human=True, reason=reason, risk_category="exfiltration"), reason
    if run.tainted and not evaluation.requires_human and evaluation.severity != ActionSeverity.CRITICAL:
        source = ", ".join(run.taint_sources[-3:])
        reason = (f"Untrusted content entered this run ({source}); "
                  f"'{tool}' can send data out, so it needs your approval")
        severity = max(evaluation.severity, ActionSeverity.DANGEROUS, key=_rank)
        return dataclasses.replace(evaluation, severity=severity, requires_human=True, reason=reason,
                                   risk_category="untrusted_egress"), reason
    return evaluation, None


def note_approved(run: Optional[RunSecurityContext], tool: str, evaluation: PolicyEvaluation) -> None:
    """The call is about to run: record what it brings into the run's context."""
    if run is None:
        return
    if evaluation.untrusted_source:
        run.tainted = True
        if tool not in run.taint_sources:
            run.taint_sources.append(tool)
    if evaluation.sensitive_read:
        run.sensitive_read = True
        if tool not in run.sensitive_sources:
            run.sensitive_sources.append(tool)


def _rank(severity: ActionSeverity) -> int:
    return {ActionSeverity.SAFE: 0, ActionSeverity.DANGEROUS: 1, ActionSeverity.CRITICAL: 2}[severity]


# ---------------------------------------------------------------- event log (SQLite)

_db_lock = threading.Lock()
_memory_events: List[Dict[str, Any]] = []  # used only when the database cannot be written


def db_path() -> Path:
    return data_dir() / "brobuddy.db"


def _connect() -> sqlite3.Connection:
    path = db_path()
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    if not path.exists():
        os.close(os.open(path, os.O_CREAT | os.O_WRONLY, 0o600))
    conn = sqlite3.connect(str(path), timeout=5)
    conn.execute("PRAGMA journal_mode=WAL")
    conn.execute("""CREATE TABLE IF NOT EXISTS security_events (
        id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL NOT NULL, run_id TEXT, tool TEXT NOT NULL,
        reason TEXT NOT NULL, severity TEXT NOT NULL)""")
    for suffix in ("", "-wal", "-shm"):
        try:
            os.chmod(str(path) + suffix, 0o600)
        except FileNotFoundError:
            pass
    return conn


def record_event(run_id: str, tool: str, reason: str, severity: str) -> int:
    """Store one security event; returns the new blocked_injections total. Never stores tool args."""
    row = {"ts": time.time(), "run_id": run_id or "", "tool": str(tool)[:120],
           "reason": redact_text(str(reason))[:500], "severity": str(severity)[:20]}
    with _db_lock:
        try:
            with _connect() as conn:
                conn.execute("INSERT INTO security_events (ts, run_id, tool, reason, severity) VALUES (?, ?, ?, ?, ?)",
                             (row["ts"], row["run_id"], row["tool"], row["reason"], row["severity"]))
                total = conn.execute("SELECT COUNT(*) FROM security_events").fetchone()[0]
            conn.close()
            return int(total) + len(_memory_events)
        except sqlite3.Error:
            _memory_events.append(row)
            return len(_memory_events)


def stats(limit: int = LAST_EVENTS) -> Dict[str, Any]:
    """{blocked_injections, last_events[]} for the security API route."""
    with _db_lock:
        events: List[Dict[str, Any]] = []
        total = 0
        try:
            with _connect() as conn:
                total = conn.execute("SELECT COUNT(*) FROM security_events").fetchone()[0]
                cursor = conn.execute("SELECT id, ts, run_id, tool, reason, severity FROM security_events "
                                      "ORDER BY id DESC LIMIT ?", (max(1, int(limit)),))
                events = [dict(zip(("id", "ts", "run_id", "tool", "reason", "severity"), r)) for r in cursor]
            conn.close()
        except sqlite3.Error:
            pass
        events = (list(reversed(_memory_events)) + events)[:max(1, int(limit))]
        return {"blocked_injections": int(total) + len(_memory_events), "last_events": events}


# ---------------------------------------------------------------- approval tickets

_TICKET_TTL = 600.0
_tickets: Dict[str, List[float]] = {}
_ticket_lock = threading.Lock()


def _fingerprint(tool: str, args: Dict[str, Any]) -> str:
    blob = json.dumps({"tool": tool, "args": args or {}}, sort_keys=True, default=str)
    return hashlib.sha256(blob.encode("utf-8")).hexdigest()


def needs_ticket(tool: str) -> bool:
    return tool in CODE_EXEC_TOOLS or tool in {"run_macro", "install_pack", "start_macro_recording"}


def issue_ticket(tool: str, args: Dict[str, Any]) -> None:
    if not needs_ticket(tool):
        return
    now = time.monotonic()
    with _ticket_lock:
        for key in [k for k, v in _tickets.items() if all(now - t > _TICKET_TTL for t in v)]:
            del _tickets[key]
        _tickets.setdefault(_fingerprint(tool, args), []).append(now)


def consume_ticket(tool: str, args: Dict[str, Any]) -> bool:
    """True once per approval of exactly this (tool, args)."""
    now = time.monotonic()
    with _ticket_lock:
        stamps = [t for t in _tickets.get(_fingerprint(tool, args), []) if now - t <= _TICKET_TTL]
        if not stamps:
            _tickets.pop(_fingerprint(tool, args), None)
            return False
        stamps.pop(0)
        if stamps:
            _tickets[_fingerprint(tool, args)] = stamps
        else:
            _tickets.pop(_fingerprint(tool, args), None)
        return True


__all__ = ["RunSecurityContext", "begin_run", "end_run", "current_run", "apply_run_rules", "note_approved",
           "record_event", "stats", "db_path", "issue_ticket", "consume_ticket", "needs_ticket",
           "NETWORK_EGRESS_TOOLS"]
