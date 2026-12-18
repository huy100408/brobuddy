"""BroBuddy reminders API. Master token only (this Mac's app): reminders are personal data."""
from __future__ import annotations

from datetime import datetime

from fastapi import APIRouter, Depends, HTTPException, Request

from brobuddy_server.auth import require_master_token
from brobuddy_server.routes.ambient import bounded_json

router = APIRouter(prefix="/api/reminders", tags=["reminders"], dependencies=[Depends(require_master_token)])


def _store(request: Request):
    return request.app.state.server_state.reminders.store


def _check_id(rid: str) -> str:
    if len(rid) > 40:
        raise HTTPException(404, "Reminder not found")
    return rid


@router.get("")
async def list_all(request: Request):
    store = _store(request)
    nxt = store.next_due()
    return {"reminders": store.list(), "next_due": nxt.isoformat() if nxt else None,
            "now": datetime.now(store.tz).isoformat(timespec="seconds")}


@router.post("", status_code=201)
async def create(request: Request):
    """{"phrase": "remind me to … in 20 minutes"} or {"text": "…", "when": "…", "repeat": …}."""
    data = await bounded_json(request)
    if set(data) - {"phrase", "text", "when", "repeat", "language"}:
        raise HTTPException(422, "Use phrase, or text/when/repeat/language")
    if "phrase" in data:
        from brobuddy_core.local_commands import reminder_action
        phrase = data["phrase"]
        if not isinstance(phrase, str) or len(phrase) > 500:
            raise HTTPException(422, "phrase must be a short string")
        # The add field may omit "remind me"; the grammar needs a trigger word.
        action = reminder_action(phrase) or reminder_action(f"remind me to {phrase}")
        if action is None:
            raise HTTPException(422, "I couldn't find a task and a time in that")
        data = action.args
    from brobuddy_core.tools.reminder_tools import create_reminder
    result = await create_reminder(data.get("text", ""), data.get("when", ""), data.get("repeat", ""),
                                   data.get("language", ""))
    if not result.get("ok"):
        raise HTTPException(422, result.get("error", "Invalid reminder"))
    return {"reminder": result["reminder"], "message": result["message"]}


@router.patch("/{rid}")
async def update(rid: str, request: Request):
    data = await bounded_json(request)
    if set(data) != {"active"} or type(data["active"]) is not bool:
        raise HTTPException(422, "Only {\"active\": true|false} is accepted")
    try:
        return _store(request).set_active(_check_id(rid), data["active"])
    except KeyError:
        raise HTTPException(404, "Reminder not found") from None
    except ValueError as e:
        raise HTTPException(409, str(e)) from None


@router.delete("/{rid}")
async def delete(rid: str, request: Request):
    try:
        _store(request).delete(_check_id(rid))
    except KeyError:
        raise HTTPException(404, "Reminder not found") from None
    return {"deleted": rid}


@router.post("/{rid}/snooze")
async def snooze(rid: str, request: Request):
    data = await bounded_json(request)
    minutes = data.get("minutes")
    if set(data) != {"minutes"} or type(minutes) is not int:
        raise HTTPException(422, "Expected {\"minutes\": 5|10|15|30|60}")
    try:
        return _store(request).snooze(_check_id(rid), minutes)
    except KeyError:
        raise HTTPException(404, "Reminder not found") from None
    except ValueError as e:
        raise HTTPException(422, str(e)) from None


@router.post("/{rid}/done")
async def done(rid: str, request: Request):
    if await bounded_json(request, optional=True):
        raise HTTPException(422, "No body expected")
    try:
        return _store(request).done(_check_id(rid))
    except KeyError:
        raise HTTPException(404, "Reminder not found") from None
