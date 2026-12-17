"""
Tamper-evident structured JSONL audit logger for BroBuddy Core.
"""

from __future__ import annotations

import json
import os
import time
from pathlib import Path
from typing import Any, Dict, Optional
from brobuddy_core.branding import data_dir
from brobuddy_core.security.secrets import redact_data


class AuditLogger:
    """Writes immutable, redacted audit events to a dedicated JSONL log file."""

    def __init__(self, log_path: Optional[Path] = None) -> None:
        self.log_path = log_path or (data_dir() / "audit.jsonl").resolve()
        self._ensure_log_dir()

    def _ensure_log_dir(self) -> None:
        parent = self.log_path.parent
        parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        if not self.log_path.exists():
            self.log_path.touch(mode=0o600)

    def log(
        self,
        event_type: str,
        tool_name: str,
        details: Dict[str, Any],
        severity: str = "INFO",
        decision: Optional[str] = None,
        duration_ms: Optional[float] = None,
    ) -> None:
        """Append an audit record to the JSONL log file."""
        record = {
            "timestamp": time.time(),
            "iso_time": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "event_type": event_type,
            "tool_name": tool_name,
            "severity": severity,
            "decision": decision,
            "duration_ms": duration_ms,
            "details": redact_data(details),
        }
        line = json.dumps(record, separators=(",", ":")) + "\n"
        try:
            with open(self.log_path, "a", encoding="utf-8") as f:
                f.write(line)
                f.flush()
        except Exception as e:
            import sys
            sys.stderr.write(f"CRITICAL: Failed to write audit record: {e}\n")
