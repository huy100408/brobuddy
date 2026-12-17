"""
Security Gatekeeper approval management REST endpoints.
Allows listing pending Human-in-the-Loop approval requests and resolving them remotely.
"""

from __future__ import annotations

from typing import Optional
from fastapi import APIRouter, Depends, HTTPException, Request
from pydantic import BaseModel
from brobuddy_server.auth import verify_http_token

router = APIRouter(prefix="/api/security", tags=["security"])


@router.get("/shield", dependencies=[Depends(verify_http_token)])
def shield_stats():
    from brobuddy_core.security import shield
    return shield.stats()


class ApprovalResolveRequest(BaseModel):
    request_id: str
    decision: str  # "APPROVE", "DENY", "SECURE_INPUT"
    secret_value: Optional[str] = None
    user_note: Optional[str] = "Resolved via Security REST API"


@router.get("/pending")
async def get_pending_approvals(
    request: Request,
    _token: str = Depends(verify_http_token),
):
    """Retrieve all currently active Human-in-the-Loop Security Gatekeeper approval requests."""
    server_state = request.app.state.server_state
    pending = server_state.approvals.get_pending_requests()

    results = []
    default_timeout = getattr(server_state.approvals, "default_timeout", 120)
    for r in pending:
        results.append({
            "request_id": r.request_id,
            "tool_name": r.tool_name,
            "tool_args": r.tool_args,
            "severity": r.severity.value if hasattr(r.severity, "value") else str(r.severity),
            "reason": r.reason,
            "requires_masked_input": r.requires_masked_input,
            "created_at": r.created_at,
            "timeout_at": r.created_at + default_timeout,
            "highlight_box": r.highlight_box,
            "has_snapshot": bool(getattr(r, "screen_crop_base64", None)),
        })

    return {"pending_count": len(results), "requests": results}


@router.post("/approve")
async def resolve_approval(
    req: ApprovalResolveRequest,
    request: Request,
    _token: str = Depends(verify_http_token),
):
    """Resolve a pending approval request with APPROVE, DENY, or SECURE_INPUT."""
    server_state = request.app.state.server_state
    raw_decision = req.decision.strip().upper()

    try:
        from brobuddy_core.security.approvals import ApprovalDecisionType
        if raw_decision == "APPROVE":
            dec = ApprovalDecisionType.APPROVE
        elif raw_decision == "SECURE_INPUT":
            dec = ApprovalDecisionType.SECURE_INPUT
        else:
            dec = ApprovalDecisionType.DENY
    except ImportError:
        dec = raw_decision  # type: ignore

    success = await server_state.approvals.resolve_request(
        request_id=req.request_id,
        decision=dec,
        secret_value=req.secret_value,
        user_note=req.user_note,
    )

    if not success:
        raise HTTPException(status_code=404, detail=f"Approval request '{req.request_id}' not found or already expired")

    return {
        "status": "ok",
        "request_id": req.request_id,
        "decision": raw_decision,
        "message": "Approval decision applied successfully",
    }
