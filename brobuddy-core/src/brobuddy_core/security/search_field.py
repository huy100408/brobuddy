"""Is the keyboard focus in a search / address / launcher field, where plain Return only searches?

Return anywhere else in a non-terminal app asks (it may send a message or submit a form). A search
box is the one place that is annoying and harmless, so plain Return is SAFE there. The decision is
made from the focused accessibility element the gatekeeper just probed; **anything unknown is
"not a search field"** (fail closed), chat/mail apps only count the real macOS search-field type,
and a field whose own label mentions message / reply / compose never counts.
"""
from __future__ import annotations

import re
from typing import Any, Dict, Optional

from brobuddy_core.security.sensitive import fold

_TEXT_ROLES = frozenset({"AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"})

LAUNCHER_BUNDLES = frozenset(b.casefold() for b in (
    "com.apple.Spotlight", "com.raycast.macos", "com.runningwithcrayons.Alfred", "com.runningwithcrayons.Alfred-3",
    "at.obdev.LaunchBar", "com.blacktree.Quicksilver", "com.lwouis.alt-tab-macos",
))
# Chat, messaging and mail clients (native apps): a text field here is a compose box unless it is
# the real AXSearchField. Browsers are not listed: web chats are told apart by the field's label.
CHAT_BUNDLES = frozenset(b.casefold() for b in (
    "com.apple.MobileSMS", "com.apple.mail", "com.tinyspeck.slackmacgap", "com.hnc.Discord", "com.hnc.Discord.canary",
    "net.whatsapp.WhatsApp", "WhatsApp", "desktop.WhatsApp", "com.facebook.archon", "com.facebook.archon.developerid",
    "com.vng.zalo", "com.vng.zalo.mac", "ru.keepcoder.Telegram", "org.telegram.desktop", "com.tdesktop.Telegram",
    "org.whispersystems.signal-desktop", "com.microsoft.teams2", "com.microsoft.teams", "com.skype.skype",
    "com.viber.osx", "jp.naver.line.mac", "com.tencent.xinWeChat", "com.readdle.smartemail-Mac", "com.microsoft.Outlook",
    "com.google.chat", "us.zoom.xos", "com.apple.FaceTime",
))
_CHAT_PREFIXES = ("com.vng.zalo", "com.facebook.archon", "net.whatsapp", "com.hnc.discord")

_SEARCH_WORDS = re.compile(r"\b(?:search|spotlight|omnibox|find|tim kiem|tim|address and search|address bar|location bar|url|"
                           r"search or enter address|thanh dia chi)\b")
_COMPOSE_WORDS = re.compile(r"\b(?:message|messages|reply|compose|chat|comment|caption|subject|body|cc|bcc|"
                            r"tin nhan|soan|tra loi|nhap tin|binh luan|noi dung|chu de)\b")


def _text(focus: Dict[str, Any], *names: str) -> str:
    return " ".join(str(focus.get(n) or "") for n in names)


def is_chat_app(bundle: Optional[str]) -> bool:
    if not bundle:
        return False
    b = bundle.casefold()
    return b in CHAT_BUNDLES or b.startswith(_CHAT_PREFIXES)


def is_search_focus(bundle: Optional[str], focus: Any) -> bool:
    """True only when plain Return in the focused element just runs a search. Fails closed."""
    if not bundle or not isinstance(focus, dict) or focus.get("sensitive"):
        return False
    role, subrole = str(focus.get("role") or ""), str(focus.get("subrole") or "")
    if role not in _TEXT_ROLES:
        return False
    labels = fold(_text(focus, "title", "description", "help", "identifier", "placeholder", "role_description"))
    if role == "AXSearchField" or subrole == "AXSearchField":
        return True  # the real macOS search-field type, in any app
    if _COMPOSE_WORDS.search(labels):
        return False
    b = bundle.casefold()
    if is_chat_app(b):
        return False
    if b in LAUNCHER_BUNDLES:
        return True
    # A plain text field / combo box / textarea (browser address bar, a page's search box): its own label says so.
    return bool(_SEARCH_WORDS.search(labels))
