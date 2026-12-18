"""Which key presses can send, quit, delete or power off something, rated from the parsed chord.

The agent can express a shortcut many ways ("cmd+q", "Command Q", ["cmd", "q"], key="q" +
modifiers=["command"]). ``parse_chord`` folds them all into (modifiers, key); ``classify`` looks the
chord up in the data tables below. Everything here only ever makes the policy stricter.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from typing import Any, Dict, FrozenSet, List, Optional, Tuple

_MODIFIERS = {
    "cmd": "cmd", "command": "cmd", "meta": "cmd", "super": "cmd", "win": "cmd", "windows": "cmd", "\u2318": "cmd",
    "ctrl": "ctrl", "control": "ctrl", "ctl": "ctrl", "\u2303": "ctrl",
    "alt": "alt", "opt": "alt", "option": "alt", "\u2325": "alt",
    "shift": "shift", "\u21e7": "shift",
}
_KEYS = {
    "return": "return", "enter": "return", "kp_enter": "return", "keypad_enter": "return", "numpad_enter": "return",
    "kpenter": "return", "numpadenter": "return", "ret": "return", "\n": "return", "\r": "return", "\u21a9": "return",
    "\u2305": "return",
    "delete": "delete", "backspace": "delete", "del": "delete", "forwarddelete": "delete", "forward_delete": "delete",
    "kp_delete": "delete", "\u232b": "delete", "\u2326": "delete",
    "esc": "esc", "escape": "esc", "\u238b": "esc",
    "power": "power", "eject": "eject", "poweroff": "power",
}


def _norm_mod(token: str) -> Optional[str]:
    return _MODIFIERS.get(token.strip().casefold())


def _norm_key(token: str) -> str:
    if token in ("\n", "\r", "\r\n"):
        return "return"
    t = token.strip().casefold()
    return _KEYS.get(t, t)


def _tokens(value: Any) -> List[str]:
    if value is None:
        return []
    if isinstance(value, (list, tuple, set, frozenset)):
        out: List[str] = []
        for item in value:
            out.extend(_tokens(item))
        return out
    text = str(value)
    if text in ("\n", "\r", "\r\n"):
        return [text[0]]
    text = text.strip()
    if not text:
        return []
    if len(text) == 1:
        return [text]
    text = re.sub(r"([\u2318\u2303\u2325\u21e7])", r" \1 ", text)  # glyph chords like "\u2318\u21e7\u232b"
    text = re.sub(r"([\u232b\u2326\u238b\u21a9\u2305])", r" \1 ", text)
    parts = [p for p in re.split(r"[+\s,]+", text) if p]
    if len(parts) == 1 and "-" in text.strip("-"):
        # "cmd-q" / "ctrl-shift-delete"; a lone "-" or "--" is the minus key
        parts = [p for p in text.split("-") if p] or ["-"]
        if text.endswith("-") and len(text) > 1 and text[-2] == "-":
            parts = parts + ["-"]
    return parts


def parse_chord(args: Dict[str, Any]) -> Tuple[FrozenSet[str], str]:
    """(normalised modifiers, normalised key) of a press_key / hotkey / key_chord call."""
    mods: set = set()
    keys: List[str] = []
    for field in ("modifiers", "modifier", "mods"):
        for token in _tokens(args.get(field)):
            m = _norm_mod(token)
            if m:
                mods.add(m)
    for field in ("keys", "combo", "chord", "shortcut", "key"):
        tokens = _tokens(args.get(field))
        if len(tokens) == 1:
            keys.append(_norm_key(tokens[0]))
            continue
        for token in tokens[:-1]:
            m = _norm_mod(token)
            if m:
                mods.add(m)
            else:
                keys.append(_norm_key(token))
        if tokens:
            m = _norm_mod(tokens[-1])
            if m:
                mods.add(m)  # a combo made only of modifiers has no key
            else:
                keys.append(_norm_key(tokens[-1]))
    return frozenset(mods), (keys[-1] if keys else "")


@dataclass(frozen=True)
class ShortcutRule:
    mods: FrozenSet[str]
    key: str
    critical: bool
    human: bool
    category: str
    what: str  # "Quit {app}" style phrase, completed by the policy into a friendly card


def _r(mods: str, key: str, what: str, *, critical: bool = False, human: bool = True,
       category: str = "destructive_shortcut") -> ShortcutRule:
    return ShortcutRule(frozenset(m for m in mods.split("+") if m), key, critical, human, category, what)


# Data-driven. Exact modifier sets: extra modifiers change the meaning, so they are listed explicitly.
SHORTCUT_RULES: Tuple[ShortcutRule, ...] = (
    _r("cmd", "q", "quit {app} and may lose unsaved work"),
    _r("cmd+alt", "q", "quit {app} and may lose unsaved work"),
    _r("cmd", "w", "close the window or tab in {app} and may lose unsaved work"),
    _r("cmd+alt", "w", "close every window of {app} and may lose unsaved work"),
    _r("cmd+shift", "w", "close the whole window in {app} and may lose unsaved work"),
    _r("cmd", "delete", "delete the selected item in {app}"),
    _r("cmd+alt", "delete", "delete the selected item in {app} right away"),
    _r("cmd+shift", "delete", "empty the Trash", critical=True),
    _r("cmd+shift+alt", "delete", "empty the Trash without asking", critical=True),
    _r("cmd+alt", "esc", "open Force Quit and may close an app"),
    _r("cmd+alt+shift", "esc", "force-quit {app}", critical=True),
    _r("cmd+shift", "q", "log you out of your Mac", critical=True),
    _r("cmd+shift+alt", "q", "log you out of your Mac right away", critical=True),
    # Lock screen loses the session but destroys nothing: DANGEROUS, a person is not required.
    _r("cmd+ctrl", "q", "lock your screen, so BroBuddy can no longer continue", human=False, category="lock_screen"),
    _r("ctrl", "power", "show the shut down dialog", critical=True),
    _r("cmd+ctrl", "power", "restart your Mac", critical=True),
    _r("cmd+ctrl", "eject", "restart your Mac", critical=True),
    _r("cmd+alt", "power", "put your Mac to sleep", critical=True),
    _r("cmd+alt", "eject", "put your Mac to sleep", critical=True),
    _r("cmd+ctrl+alt", "power", "shut down your Mac", critical=True),
    _r("cmd+ctrl+alt", "eject", "shut down your Mac", critical=True),
    _r("", "power", "press the power key", critical=True),
)
_RULES = {(r.mods, r.key): r for r in SHORTCUT_RULES}

# Return with only these modifiers inserts a newline in nearly every chat / mail / text field.
NEWLINE_MODIFIERS = frozenset({"shift", "alt"})


def lookup(mods: FrozenSet[str], key: str) -> Optional[ShortcutRule]:
    return _RULES.get((mods, key))


def is_return(key: str) -> bool:
    return key == "return"


def return_may_send(mods: FrozenSet[str], key: str) -> bool:
    """Plain Return and cmd/ctrl+Return send or submit; shift/option+Return only add a line."""
    return is_return(key) and not (mods and mods <= NEWLINE_MODIFIERS)


# ---------------------------------------------------------------------------------------------
# Navigation chords that only move around (scroll, back/forward, reload, tabs, zoom, find). They
# cannot send, delete or quit anything, so a *known, non-terminal* frontmost app may receive them
# without the strict-mode "ask for every key press". Close-tab (cmd+w) is NOT here: it always asks.
# Everything else, and every chord in a terminal, an unknown app or BroBuddy itself, is unchanged.
BROWSER_BUNDLES = frozenset(b.casefold() for b in (
    "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome", "com.google.Chrome.beta",
    "com.google.Chrome.dev", "com.google.Chrome.canary", "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition",
    "org.mozilla.nightly", "company.thebrowser.Browser", "com.microsoft.edgemac", "com.microsoft.edgemac.Beta",
    "com.brave.Browser", "com.brave.Browser.beta", "com.operasoftware.Opera", "com.vivaldi.Vivaldi",
    "com.kagi.kagimacOS", "app.zen-browser.zen", "com.duckduckgo.macos.browser", "ai.perplexity.comet",
))
_BROWSER_NAV = frozenset({
    (frozenset({"cmd"}), "["), (frozenset({"cmd"}), "]"), (frozenset({"cmd"}), "r"), (frozenset({"cmd"}), "t"),
    (frozenset({"cmd"}), "="), (frozenset({"cmd"}), "-"), (frozenset({"cmd"}), "0"),
    (frozenset({"ctrl"}), "tab"), (frozenset({"ctrl", "shift"}), "tab"),
    (frozenset({"cmd", "shift"}), "["), (frozenset({"cmd", "shift"}), "]"),
})
_ANY_APP_NAV = frozenset({
    (frozenset(), "pageup"), (frozenset(), "pagedown"), (frozenset(), "home"), (frozenset(), "end"),
    (frozenset({"cmd"}), "f"), (frozenset({"cmd"}), "up"), (frozenset({"cmd"}), "down"),
})
_NO_CMD_DOWN = frozenset({"com.apple.finder"})  # cmd+down opens the selected item there


def is_safe_navigation(mods: FrozenSet[str], key: str, bundle: Optional[str]) -> bool:
    """True for a view-only chord in a known, non-terminal app (see above). Fails closed on no bundle."""
    if not bundle:
        return False
    b = bundle.casefold()
    chord = (mods, key)
    if chord in _BROWSER_NAV:
        return b in BROWSER_BUNDLES
    if chord in _ANY_APP_NAV:
        return not (key == "down" and mods and b in _NO_CMD_DOWN)
    return False
