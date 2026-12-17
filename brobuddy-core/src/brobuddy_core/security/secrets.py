"""
Secret detection, masking, and redaction utilities for BroBuddy Core.
"""

from __future__ import annotations

import re
from typing import Any, Dict, List, Tuple

# Order matters: specific prefixes (sk-ant-) before generic ones (sk-).
REDACTION_RULES: List[Tuple[str, re.Pattern]] = [
    ("PRIVATE_KEY", re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----.*?-----END [A-Z ]*PRIVATE KEY-----", re.DOTALL)),
    ("ANTHROPIC_KEY", re.compile(r"\bsk-ant-[A-Za-z0-9_\-]{20,}")),
    ("OPENAI_KEY", re.compile(r"\bsk-(?:proj-|svcacct-|admin-)?[A-Za-z0-9_-]{20,}")),
    ("BROBUDDY_BRIDGE_KEY", re.compile(r"jv_[a-zA-Z0-9_\-]{32,}", re.IGNORECASE)),
    ("GOOGLE_API_KEY", re.compile(r"AIza[0-9A-Za-z_\-]{35}")),
    ("GITHUB_TOKEN", re.compile(r"\b(?:ghp|gho|ghu|ghs|ghr)_[0-9A-Za-z]{36,}|\bgithub_pat_[0-9A-Za-z_]{22,}")),
    ("SLACK_TOKEN", re.compile(r"\bxox[abposre]-[0-9A-Za-z-]{10,}|https://hooks\.slack\.com/services/[A-Za-z0-9/_-]+")),
    ("AWS_KEY", re.compile(r"\b(?:AKIA|ABIA|ACCA|ASIA)[0-9A-Z]{16}\b")),
    ("SUPABASE_KEY", re.compile(r"\bsb_secret_[A-Za-z0-9_\-]{20,}|\bsbp_[a-f0-9]{40}\b")),
    # JWTs, incl. Supabase service_role / anon keys (header.payload.signature).
    ("JWT", re.compile(r"\beyJ[A-Za-z0-9_\-]{10,}\.eyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}")),
    ("STRIPE_KEY", re.compile(r"\b(?:sk|rk)_(?:live|test)_[0-9A-Za-z]{16,}")),
    ("BEARER_TOKEN", re.compile(r"(Bearer\s+)[a-zA-Z0-9_\-\.=]{20,}", re.IGNORECASE)),
    ("CREDIT_CARD", re.compile(r"\b(?:\d{4}[ -]?){3}\d{4}\b")),
]


def redact_text(text: str) -> str:
    """Scan and redact known secret patterns from a string."""
    if not text:
        return text
    redacted = text
    for name, pattern in REDACTION_RULES:
        if name == "BEARER_TOKEN":
            redacted = pattern.sub(r"\1[REDACTED_TOKEN]", redacted)
        elif name == "PRIVATE_KEY":
            redacted = pattern.sub("[REDACTED_PRIVATE_KEY]", redacted)
        else:
            redacted = pattern.sub(f"[REDACTED_{name}]", redacted)
    return redacted


def redact_data(data: Any) -> Any:
    """Recursively redact strings inside dictionaries, lists, or primitive data structures."""
    if isinstance(data, str):
        return redact_text(data)
    elif isinstance(data, dict):
        result: Dict[str, Any] = {}
        for k, v in data.items():
            # Check key name for sensitive terms
            if any(term in k.lower() for term in ("password", "secret", "token", "api_key", "apikey", "api-key", "credentials",
                                                  "authorization", "cookie", "private_key")):
                result[k] = "[REDACTED_SENSITIVE_FIELD]"
            else:
                result[k] = redact_data(v)
        return result
    elif isinstance(data, list):
        return [redact_data(item) for item in data]
    return data
