"""Rewrite Vietnamese replies into words a TTS voice reads correctly.

Fish Audio and the system Vietnamese voices read raw digits inconsistently
(often in English, or digit by digit), so "2026", "14:30", "6/12" and "50%"
sound wrong. This expands them into standard Northern Vietnamese wording
("nghìn", "linh") before synthesis. Text without numbers or symbols is
returned unchanged. The Swift twin in VietnameseSpeechText.swift must stay in
step; both are checked against tests/fixtures/vi_speech_cases.json.
"""
from __future__ import annotations

import re

_DIGITS = ["không", "một", "hai", "ba", "bốn", "năm", "sáu", "bảy", "tám", "chín"]
_SCALES = ["", "nghìn", "triệu", "tỷ", "nghìn tỷ", "triệu tỷ"]
_LETTER = r"A-Za-zÀ-ỹĐđ"

_UNITS = [
    ("km/h", "ki lô mét trên giờ"), ("°C", "độ xê"), ("°F", "độ ép"), ("m²", "mét vuông"),
    ("km", "ki lô mét"), ("kg", "ki lô gam"), ("cm", "xăng ti mét"), ("mm", "mi li mét"),
    ("ml", "mi li lít"), ("mg", "mi li gam"), ("GB", "gi ga bai"), ("MB", "mê ga bai"),
    ("VNĐ", "đồng"), ("VND", "đồng"), ("USD", "đô la"), ("tr", "triệu"),
    ("%", "phần trăm"), ("°", "độ"), ("đ", "đồng"), ("₫", "đồng"), ("k", "nghìn"),
    ("m", "mét"), ("g", "gam"),
]
_UNIT_WORDS = dict(_UNITS)
_UNIT_RE = "|".join(re.escape(u) for u, _ in _UNITS)
_NUMBER_RE = r"\d+(?:[.,]\d+)*"


def _triple(n: int, full: bool) -> list[str]:
    """Read 0-999. `full` adds "không trăm"/"linh" inside a larger number."""
    hundreds, tens, units = n // 100, n // 10 % 10, n % 10
    words: list[str] = []
    if hundreds or full:
        words += [_DIGITS[hundreds], "trăm"]
    if tens == 0:
        if units:
            if hundreds or full:
                words.append("linh")
            words.append(_DIGITS[units])
    elif tens == 1:
        words.append("mười")
        if units == 5:
            words.append("lăm")
        elif units:
            words.append(_DIGITS[units])
    else:
        words += [_DIGITS[tens], "mươi"]
        words += {0: [], 1: ["mốt"], 4: ["tư"], 5: ["lăm"]}.get(units, [_DIGITS[units]])
    return words


def number_words(n: int) -> str:
    if n == 0:
        return "không"
    if n < 0:
        return "âm " + number_words(-n)
    groups: list[int] = []
    while n:
        groups.append(n % 1000)
        n //= 1000
    if len(groups) > len(_SCALES):
        return digit_words(str(sum(g * 1000 ** i for i, g in enumerate(groups))))
    words: list[str] = []
    for index in range(len(groups) - 1, -1, -1):
        value = groups[index]
        if value == 0:
            continue
        words += _triple(value, full=bool(words))
        if _SCALES[index]:
            words.append(_SCALES[index])
    return " ".join(words)


def digit_words(digits: str) -> str:
    return " ".join(_DIGITS[int(d)] for d in digits if d.isdigit())


def _fraction_words(digits: str) -> str:
    if digits.startswith("0") or len(digits) > 3:
        return digit_words(digits)
    return number_words(int(digits))


def read_number(token: str) -> str:
    """Read a written number, deciding whether '.'/',' group thousands or mark decimals."""
    if "." in token and "," in token:
        decimal = "." if token.rfind(".") > token.rfind(",") else ","
        whole, _, fraction = token.rpartition(decimal)
        return number_words(int(re.sub(r"\D", "", whole))) + " phẩy " + _fraction_words(fraction)
    for sep in ".,":
        if sep not in token:
            continue
        parts = token.split(sep)
        grouped = 1 <= len(parts[0]) <= 3 and all(len(p) == 3 for p in parts[1:])
        if grouped and (len(parts) > 2 or parts[0] != "0"):
            return number_words(int("".join(parts)))
        if len(parts) == 2:
            return number_words(int(parts[0])) + " phẩy " + _fraction_words(parts[1])
        return " chấm ".join(number_words(int(p)) for p in parts)  # versions, IP addresses
    return number_words(int(token))


def _month(n: int) -> str:
    return "tư" if n == 4 else number_words(n)


def _ordinal(n: int) -> str:
    return {1: "nhất", 4: "tư"}.get(n, number_words(n))


def _date(day: str, month: str, year: str | None, preceded_by_day: bool) -> str | None:
    d, m = int(day), int(month)
    if not (1 <= d <= 31 and 1 <= m <= 12):
        return None
    words = ("" if preceded_by_day else "ngày ") + f"{number_words(d)} tháng {_month(m)}"
    if year:
        words += " năm " + number_words(int(year))
    return words


def normalize_vietnamese_speech(text: str) -> str:
    if not text:
        return ""
    s = re.sub(r"https?://\S+|www\.\S+", "đường dẫn", text)
    s = s.replace("v.v.", "vân vân").replace("&", " và ")
    s = re.sub(r"\bTP\.?\s?HCM\b", "Thành phố Hồ Chí Minh", s)
    s = re.sub(r"\bTP\.\s?", "thành phố ", s)
    # The assistant's name, as a Vietnamese speaker says it. Domains (brobuddy.ai) stay.
    s = re.sub(r"\bbro[\s-]?buddy\b(?!\.[A-Za-z])", "Brô Bá-đi", s, flags=re.I)
    # The pre-rename name, still in old chats and saved notes (not spelled J-A-R-V-I-S).
    s = re.sub(r"\bJ\.A\.R\.V\.I\.S\.(?=\s+[a-zà-ỹđ])", "Gia vít", s)
    s = re.sub(r"\bJ\.?A\.?R\.?V\.?I\.?S\b(?!\.[A-Za-z])", "Gia vít", s, flags=re.I)

    # Phone numbers are read digit by digit.
    s = re.sub(r"(?<![\d.,])(?:\+84|0)\d{9,10}(?![\d.,])", lambda m: " " + digit_words(m.group()) + " ", s)

    def full_date(m: re.Match) -> str:
        spoken = _date(m.group(2), m.group(3), m.group(4), bool(m.group(1)))
        return (m.group(1) or "") + spoken if spoken else m.group()
    s = re.sub(r"(ngày\s+|mùng\s+)?\b(\d{1,2})[/-](\d{1,2})[/-](\d{2}|\d{4})\b", full_date, s, flags=re.I)

    def short_date(m: re.Match) -> str:
        spoken = _date(m.group(2), m.group(3), None, bool(m.group(1)))
        return (m.group(1) or "") + spoken if spoken else m.group()
    s = re.sub(r"(ngày\s+|mùng\s+)?\b(\d{1,2})/(\d{1,2})\b(?!/\d)", short_date, s, flags=re.I)

    def clock(m: re.Match) -> str:
        hour, minute = int(m.group(1)), int(m.group(2) or 0)
        if hour > 24 or minute > 59:
            return m.group()
        return f" {number_words(hour)} giờ" + (f" {number_words(minute)} phút" if minute else "") + " "
    s = re.sub(r"\b(\d{1,2}):(\d{2})(?::\d{2})?\b", clock, s)
    s = re.sub(rf"\b(\d{{1,2}})h(\d{{2}})?(?![{_LETTER}\d])", clock, s)

    s = re.sub(r"\b(tháng)\s+(\d{1,2})\b",
               lambda m: f"{m.group(1)} {_month(int(m.group(2)))}" if 1 <= int(m.group(2)) <= 12 else m.group(), s,
               flags=re.I)
    s = re.sub(r"\b(thứ)\s+(\d{1,2})\b", lambda m: f"{m.group(1)} {_ordinal(int(m.group(2)))}", s, flags=re.I)

    # Currency written before the amount.
    s = re.sub(rf"\$\s?({_NUMBER_RE})", lambda m: f"{m.group(1)} USD", s)
    s = re.sub(rf"€\s?({_NUMBER_RE})", lambda m: f"{m.group(1)} ơ rô", s)

    # Ranges and negative numbers.
    s = re.sub(r"(?<=\d)\s*[–—-]\s*(?=\d)", " đến ", s)
    s = re.sub(rf"(?<![{_LETTER}\d])-(?=\d)", " âm ", s)

    def amount(m: re.Match) -> str:
        unit = m.group(2)
        words = read_number(m.group(1))
        return f" {words} {_UNIT_WORDS[unit]} " if unit else f" {words} "
    s = re.sub(rf"(?<![\w.,])({_NUMBER_RE})(?:\s?({_UNIT_RE})(?![{_LETTER}\d]))?", amount, s)

    s = re.sub(r"[ \t]+", " ", s)
    s = re.sub(r" +([,.!?;:…)])", r"\1", s)
    return s.strip()
