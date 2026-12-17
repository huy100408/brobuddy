"""One shared definition of "sensitive field" and "irreversible control" (English + Vietnamese).

Every place that decides whether a UI element or a piece of text is private uses this module:
pointing and highlighting, click and typing policy, the macro recorder, the draw tools. The
macOS Swift app mirrors the same rules from ``tests/fixtures/sensitive_fields.json``; change a
rule here only together with a fixture case.

Matching is case-insensitive, diacritic-insensitive and whole-word. A few Vietnamese words
collapse onto common English/Vietnamese words once the tone marks are gone (``gỡ`` -> ``go``,
``bán`` -> ``ban``, ``đăng`` -> ``dang``), so those only match with their diacritics, or as the
unambiguous multi-word phrase (``gỡ bỏ`` / ``go bo``).
"""

from __future__ import annotations

import re
import unicodedata
from typing import Iterable, List, Optional, Tuple

# AX roles whose content is never read, matched or pointed at.
SECURE_ROLES = frozenset({"AXSecureTextField"})
# Roles that take typed input. A sensitive *label* on one of these makes the element sensitive;
# on a button or static text it is just a caption ("Forgot password?").
INPUT_ROLES = frozenset({"AXTextField", "AXTextArea", "AXComboBox", "AXSecureTextField", "AXSearchField"})
# Opening a menu bar title never performs the action named in it.
MENU_OPENER_ROLES = frozenset({"AXMenuBarItem"})

_CAMEL = re.compile(r"(?<=[a-z])(?=[A-Z])")


def _prepare(text: object) -> str:
    """NFC text with camelCase split ("cardNumber" -> "card Number"), underscores/dashes as spaces."""
    s = unicodedata.normalize("NFC", str(text or ""))
    s = _CAMEL.sub(" ", s)
    s = re.sub(r"[_\-\u2010-\u2015]+", " ", s)
    s = re.sub(r"['\u2019`]", "", s)
    return re.sub(r"\s+", " ", s).strip().casefold()


def fold(text: object) -> str:
    """Lowercase, no diacritics (``đ`` -> ``d``), for whole-word matching."""
    s = unicodedata.normalize("NFD", _prepare(text).replace("đ", "d"))
    return unicodedata.normalize("NFC", "".join(c for c in s if unicodedata.category(c) != "Mn"))


def _compile(parts: Iterable[str], flags: int = 0) -> re.Pattern:
    return re.compile(r"(?<![^\W_])(?:" + "|".join(parts) + r")(?![^\W_])", flags)


# --------------------------------------------------------------------------- sensitive text

_SENSITIVE_FOLDED = _compile([
    # credentials
    r"pass ?words?", r"passwd", r"pwd", r"pass ?codes?", r"pass ?phrases?", r"credentials?", r"secrets?",
    r"pin(?! (?:to|tab|tabs|this|it|the|message|chat|post|note|item|on|in|as|up|down)(?![^\W_]))",
    r"secure text(?: field)?",
    # payment cards
    r"cv[cv]2?", r"csc", r"card verification(?: value| code)?", r"card security code",
    r"(?:credit|debit|bank|atm|payment) cards?", r"card (?:number|no|num|details|#)", r"cc (?:number|csc|exp|cvc|num)",
    r"(?:expiry|expiration|expire)(?: date)?", r"exp date", r"security code",
    # identity
    r"ssn", r"social security(?: number)?", r"tax id", r"tax identification(?: number)?", r"taxpayer(?: id)?",
    r"passport(?: number| no| id)?", r"drivers? licen[cs]e(?: number)?", r"driving licen[cs]e(?: number)?",
    # one-time codes
    r"otp", r"one time (?:pass ?words?|codes?|pins?)", r"2fa", r"two ?(?:factor|step)(?: code)?",
    r"verification codes?", r"auth(?:entication)? codes?", r"authenticator(?: code)?", r"security answer",
    # bank
    r"banks?", r"routing number", r"account number", r"acct number", r"iban", r"swift(?: code| number| ?/ ?bic)", r"bic ?/ ?swift",
    r"bic code", r"sort code",
    # keys and secrets
    r"seed phrase", r"recovery phrase", r"secret recovery(?: phrase)?", r"mnemonic(?: phrase)?", r"recovery (?:key|code)s?",
    r"backup phrase", r"private keys?", r"secret keys?", r"api ?keys?", r"api ?tokens?", r"access tokens?",
    r"auth tokens?", r"tokens?", r"bearer(?: token)?", r"client secret",
    # Vietnamese (without tone marks; unambiguous once folded)
    r"mat khau", r"ma pin", r"ma otp", r"ma xac thuc", r"ma xac minh", r"ma bao mat", r"ma the", r"ma 2fa",
    r"so the tin dung", r"so the ngan hang", r"so the atm", r"so tai khoan", r"cccd", r"cmnd", r"can cuoc cong dan",
    r"chung minh nhan dan", r"ho chieu", r"ma so thue", r"bang lai xe", r"giay phep lai xe", r"cum tu khoi phuc",
    r"ma khoi phuc", r"khoa rieng", r"khoa api", r"xac thuc hai yeu to",
])
# "số thẻ" folds to "so the" ("so the user..."), so it needs its tone marks.
_SENSITIVE_ACCENTED = _compile([r"số thẻ", r"mật khẩu", r"mã pin", r"mã otp"])


def is_sensitive_text(text: object) -> bool:
    """True when the text names a credential, payment, identity or recovery secret."""
    if not text:
        return False
    s = str(text)
    return bool(_SENSITIVE_FOLDED.search(fold(s)) or _SENSITIVE_ACCENTED.search(_prepare(s)))


_SSN = re.compile(r"(?<!\d)\d{3}[- ]\d{2}[- ]\d{4}(?!\d)")
_IBAN = re.compile(r"(?<![A-Za-z0-9])[A-Za-z]{2}\d{2}(?: ?[A-Za-z0-9]{4}){3,7}(?: ?[A-Za-z0-9]{1,3})?(?![A-Za-z0-9])")
_CARD = re.compile(r"(?<!\d)(?:\d[ -]?){13,19}(?!\d)")


def _luhn(digits: str) -> bool:
    total, flip = 0, False
    for ch in reversed(digits):
        d = int(ch)
        if flip:
            d = d * 2 - 9 if d > 4 else d * 2
        total += d
        flip = not flip
    return total % 10 == 0


def looks_like_secret_value(text: object) -> bool:
    """Typed text that is itself a payment card number (Luhn-valid), SSN or IBAN."""
    s = str(text or "")
    if not s:
        return False
    if _SSN.search(s):
        return True
    for m in _CARD.finditer(s):
        digits = re.sub(r"\D", "", m.group(0))
        if 13 <= len(digits) <= 19 and _luhn(digits):
            return True
    return bool(_IBAN.search(s))


_IDENTIFIER_STEMS = ("password", "passwd", "passcode", "passphrase", "creditcard", "cardnumber", "cvv", "apikey",
                     "privatekey", "seedphrase", "recoveryphrase", "securitycode", "verificationcode", "onetimecode",
                     "socialsecurity", "routingnumber", "accountnumber")


def is_secure_role(role: object = None, subrole: object = None) -> bool:
    return str(role or "") in SECURE_ROLES or str(subrole or "") in SECURE_ROLES


def is_sensitive_element(role: object = None, subrole: object = None, title: object = None,
                         description: object = None, help: object = None, identifier: object = None,  # noqa: A002
                         value_present: bool = False, placeholder: object = None,
                         role_description: object = None, protected: bool = False) -> bool:
    """True when an AX element holds, or asks for, something private.

    * secure role/subrole (password fields) or AXProtectedContent: always;
    * an input-like role (or an unknown one) whose title/description/help/identifier/placeholder
      names a sensitive thing: yes, even while empty (the user is about to type into it);
    * any other role (button, static text, link): only when it currently shows a value
      (``value_present``) and is labelled with a sensitive name, e.g. a "Card number" cell with
      the number in it. A bare "Forgot password?" button or "Password" caption is not sensitive.
    """
    role_s = str(role or "")
    if protected or is_secure_role(role_s, subrole):
        return True
    labels = " | ".join(str(v) for v in (title, description, help, identifier, placeholder) if v)
    if identifier and (not role_s or role_s in INPUT_ROLES) and any(
            stem in fold(identifier).replace(" ", "") for stem in _IDENTIFIER_STEMS):
        return True  # "userpassword", "creditcardnumber": ids are often one lowercase run
    described = " ".join(str(v) for v in (role_description,) if v)
    if "secure" in described.casefold() and "text" in described.casefold():
        return True
    if not labels or not is_sensitive_text(labels):
        return False
    return (not role_s or role_s in INPUT_ROLES) or bool(value_present)


# --------------------------------------------------------------------------- irreversible controls

# Money: always CRITICAL.
_MONEY_FOLDED = _compile([
    r"pay", r"buy", r"purchase", r"check ?out", r"transfer", r"place (?:your )?order", r"buy now", r"pay now",
    r"thanh toan", r"mua", r"chuyen khoan", r"chuyen tien", r"dat hang",
])
# Irreversible: DANGEROUS (approval).
_IRREVERSIBLE_FOLDED = _compile([
    r"send", r"delete", r"remove", r"erase", r"publish",
    r"post(?! (?:office|code|card)(?![^\W_]))",
    r"(?<!sort )(?<!reading )order(?! (?:by|history|status|number|of)(?![^\W_]))",
    r"submit", r"confirm",
    r"sign(?! ?(?:in|up|out|on|off|with|into|language)(?![^\W_]))",
    r"unsubscribe", r"uninstall",
    r"format(?! (?:text|options|painter|bar|menu|cells?|paragraph|font|as)(?![^\W_]))",
    r"empty (?:the )?trash", r"discard", r"reset", r"revoke", r"sell",
    # Vietnamese
    r"gui", r"xoa", r"nop", r"xac nhan", r"huy dang ky", r"dat lai",
    r"dang bai", r"dang tin", r"dang len", r"ban hang", r"ban ngay", r"go bo", r"go cai dat",
])
# Words that only count with their tone marks (their plain form is a common word).
_IRREVERSIBLE_ACCENTED = _compile([r"đăng", r"bán", r"gỡ"])

NONE, DANGEROUS, CRITICAL = 0, 1, 2


def classify_irreversible(texts: Iterable[object]) -> Tuple[int, str]:
    """(level, matched word) for the worst label: 0 harmless, 1 irreversible, 2 money."""
    level, word = NONE, ""
    for text in texts:
        if not text:
            continue
        s = str(text)
        folded = fold(s)
        m = _MONEY_FOLDED.search(folded)
        if m:
            return CRITICAL, m.group(0)
        m = _IRREVERSIBLE_FOLDED.search(folded) or _IRREVERSIBLE_ACCENTED.search(_prepare(s))
        if m and level < DANGEROUS:
            level, word = DANGEROUS, m.group(0)
    return level, word


def element_labels(node: dict) -> List[str]:
    """The human-readable labels of an AX node dict (title, description, value, help)."""
    return [str(node[k]) for k in ("title", "description", "value", "help") if isinstance(node.get(k), str) and node[k].strip()]


# Words that make a click sensitive on their own (kept from the original click policy).
CLICK_SENSITIVE_TERMS = ("password", "passcode", "credit card", "cvv", "keychain", "login", "bank")


def is_sensitive_ui_text(text: object) -> bool:
    low = str(text or "").lower()
    return any(term in low for term in CLICK_SENSITIVE_TERMS) or is_sensitive_text(text)


def classify_click(real_labels: Iterable[object], model_texts: Iterable[object] = (), role: object = "",
                   sensitive: bool = False) -> Tuple[int, str, str]:
    """Class of a click: (level, kind, word). level 0 none, 1 irreversible, 2 money or sensitive.

    ``real_labels`` come from the control under the click (accessibility); ``model_texts`` are
    whatever the model said it is clicking. Both count; the worse wins. A menu bar title only
    opens a menu, so it is never irreversible (it can still be sensitive).
    """
    real = [str(t) for t in real_labels if t]
    said = [str(t) for t in model_texts if t]
    if sensitive or any(is_sensitive_ui_text(t) for t in real + said):
        return CRITICAL, "sensitive", ""
    if str(role or "") in MENU_OPENER_ROLES:
        return NONE, "", ""
    level, word = classify_irreversible(real + said)
    return level, ("money" if level == CRITICAL else "irreversible" if level else ""), word
