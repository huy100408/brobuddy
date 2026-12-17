"""Compile semantic actions. Never put literal demonstrated text into a macro."""
from __future__ import annotations

from collections import Counter

from brobuddy_core.security import keys as _keys

from brobuddy_core.security import sensitive

TEXT_FIELDS = {"AXTextField", "AXTextArea", "AXComboBox", "AXSecureTextField", "AXSearchField"}


def secure(loc: dict) -> bool:
    """A field the recorder must never capture and the player must never fill from a recording.

    One shared definition (security/sensitive.py). Stricter than the element check alone: a
    sensitive label on ANY role (a "Password" button, a "Card number" group) also counts, because a
    recording must not keep such a label's text either.
    """
    labels = " ".join(str(loc.get(k, "")) for k in
                      ("title", "description", "help", "identifier", "placeholder", "role_description"))
    return bool(loc.get("secure") or sensitive.is_sensitive_element(
        loc.get("role"), loc.get("subrole"), loc.get("title"), loc.get("description"), loc.get("help"),
        loc.get("identifier"), placeholder=loc.get("placeholder"), role_description=loc.get("role_description"))
        or sensitive.is_sensitive_text(labels))


def kind(text: str) -> str:
    if "@" in text:
        return "email"
    if text and all(c.isdecimal() or c in ".,+-" for c in text):
        return "number"
    if text and all(c.isalpha() or c in " -'" for c in text):
        return "name"
    return "text"


def compile_macro(name: str, recording: list[dict], description: str = "") -> dict:
    counts = Counter()
    steps, params = [], []
    for item in recording:
        step = dict(item)
        loc = step.get("locator", {})
        action = step["action"]
        step["expect"] = {"element_exists": True} if loc else {}
        if loc.get("window"):
            step["expect"]["window_contains"] = loc["window"]
        step["risk"] = "DANGEROUS" if action in ("key_chord", "open_file", "menu_pick", "press") else "SAFE"
        if action == "key_chord":
            # Return / quit / delete steps are surfaced as irreversible in the review; the policy re-rates them live.
            mods, key = _keys.parse_chord(step)
            rule = _keys.lookup(mods, key)
            if rule is not None and rule.critical:
                step["risk"] = "CRITICAL"
        if action == "set_value":
            literal = step.pop("text", "")
            category = step.pop("kind", None) or kind(literal)
            if secure(loc) or category == "secret":
                step["text"] = "{{secret:field%d}}" % (len(steps) + 1)
                step["risk"] = "CRITICAL"
            else:
                counts[category] += 1
                key = category if counts[category] == 1 else f"{category}_{counts[category]}"
                params.append({"name": key, "prompt": f"Enter {key.replace('_', ' ')} for step {len(steps) + 1}"})
                step["text"] = "{{" + key + "}}"
                step["risk"] = "DANGEROUS"
        steps.append(step)
    return {"name": name, "description": description, "parameters": params, "steps": steps}
