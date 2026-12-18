"""Instant commands: scroll, browser navigation, zoom, find, click-at-pointer, press, type. EN + VI.

No model, no network: a whole-utterance grammar over accent-folded text. Anything that is not an
exact match returns None so the request goes to the model; nothing is ever half-run. Every action
this produces is an ordinary tool call, so it still goes through the gatekeeper and the current mode
(``close tab`` is ``cmd+w``, which always asks; ``click`` is resolved to the real control under the
pointer by the gatekeeper and asks when it cannot tell what is there).

``again`` / ``a little more`` / ``nua`` repeat the last repeatable instant action (scrolls are
scaled) for REPEAT_WINDOW seconds; the agent records executed actions with ``note_executed``.
"""
from __future__ import annotations

import re
import time
import unicodedata
from dataclasses import replace
from typing import Any, Callable, Optional

REPEAT_WINDOW = 15.0
SCROLL_DEFAULT = 5   # wheel "lines" (kCGScrollEventUnitLine); same as the older `scroll up/down`
SCROLL_PAGE = 15
SCROLL_MAX = 40
MAX_TYPED = 200
MAX_FIND = 100

# ------------------------------------------------------------------------------- folding


def fold(text: str) -> tuple[str, list[int], str]:
    """(folded text, folded-index -> original-index, NFC original). Lowercase, no diacritics, d for đ,
    runs of whitespace collapsed to one space, no leading space."""
    nfc = unicodedata.normalize("NFC", text)
    out: list[str] = []
    idx: list[int] = []
    for i, ch in enumerate(nfc):
        if ch in "đĐ":
            base = "d"
        else:
            base = "".join(c for c in unicodedata.normalize("NFD", ch) if unicodedata.category(c) != "Mn").casefold()
        for b in base:
            if b.isspace():
                if not out or out[-1] == " ":
                    continue
                b = " "
            out.append(b)
            idx.append(i)
    return "".join(out), idx, nfc


def fold_text(text: str) -> str:
    return fold(text)[0].strip()


# ------------------------------------------------------------------------------- memory

class InstantMemory:
    def __init__(self) -> None:
        self.last: Any = None
        self.at = 0.0

    def clear(self) -> None:
        self.last, self.at = None, 0.0


MEMORY = InstantMemory()


def note_executed(action: Any, *, now: Optional[float] = None, memory: Optional[InstantMemory] = None) -> None:
    """Remember a successfully executed action so ``again`` can repeat it; anything else forgets."""
    mem = memory or MEMORY
    if getattr(action, "repeat", False):
        mem.last, mem.at = action, time.monotonic() if now is None else now
    else:
        mem.clear()


# ------------------------------------------------------------------------------- action builders

def _act(tool: str, args: dict, intent: str, done: str, done_vi: str, *, repeat: bool = False, dynamic: str = "") -> Any:
    from brobuddy_core.local_commands import LocalAction
    return LocalAction(tool, args, intent, silent=True, repeat=repeat, dynamic=dynamic, done=done, done_vi=done_vi)


def _key(key: str, mods: tuple[str, ...], intent: str, done: str, done_vi: str, *, repeat: bool = False) -> Any:
    args: dict = {"key": key}
    if mods:
        args["modifiers"] = list(mods)
    return _act("press_key", args, intent, done, done_vi, repeat=repeat)


def _scroll(clicks: int) -> Any:
    word, vi = ("up", "lên") if clicks > 0 else ("down", "xuống")
    return _act("mouse_scroll", {"clicks": clicks}, f"Scrolling {word}", f"Scrolled {word}", f"Đã cuộn {vi}", repeat=True)


def _scroll_edge(top: bool) -> Any:
    return _key("up" if top else "down", ("command",), "Scrolling to the top" if top else "Scrolling to the bottom",
                "Went to the top" if top else "Went to the bottom", "Đã lên đầu trang" if top else "Đã xuống cuối trang")


_MODS = {"cmd": "command", "command": "command", "ctrl": "control", "control": "control",
         "alt": "option", "option": "option", "opt": "option", "shift": "shift"}
_NAMED_KEYS = {"enter": "return", "return": "return", "esc": "escape", "escape": "escape", "tab": "tab",
               "space": "space", "spacebar": "space", "delete": "delete", "backspace": "delete",
               "up": "up", "down": "down", "left": "left", "right": "right", "home": "home", "end": "end",
               "pageup": "pageup", "pagedown": "pagedown", "page up": "pageup", "page down": "pagedown"}
_PUNCT_KEYS = set("[]=-,./;'\\`")
_FKEYS = {f"f{i}" for i in range(1, 13)}


def _parse_chord(spec: str) -> Optional[tuple[str, tuple[str, ...]]]:
    """'cmd shift t' / 'command+[' / 'control tab' -> (key, modifiers) or None if any word is unknown."""
    spec = spec.strip()
    if not spec or len(spec) > 40:
        return None
    if spec.endswith("+"):  # "cmd+" is incomplete; a lone "+" key is not supported
        return None
    spec = re.sub(r"\bplus\b", "+", spec)
    spec = spec.replace("page up", "pageup").replace("page down", "pagedown")
    tokens = [t for t in re.split(r"[+\s]+", spec) if t]
    if not tokens or len(tokens) > 5:
        return None
    mods: list[str] = []
    for token in tokens[:-1]:
        mod = _MODS.get(token)
        if mod is None or mod in mods:
            return None
        mods.append(mod)
    last = tokens[-1]
    if last in _NAMED_KEYS:
        key = _NAMED_KEYS[last]
    elif last in _FKEYS or (len(last) == 1 and (last.isalnum() and last.isascii() or last in _PUNCT_KEYS)):
        key = last
    else:
        return None
    return key, tuple(mods)


# ------------------------------------------------------------------------------- grammar

_PREFIX = r"(?:(?:please|hay|vui long|lam on|giup(?: toi| minh| em| anh| chi)?|di|cho toi|ban oi|nay) )*"
_SUFFIX = r"(?:,? (?:please|nhe|nha|di|giup|a|nao|ngay|cho toi|ho|giup toi|sir|ban oi))*"
_TAIL = r"[\s.!?,]*"


_FRAME = re.compile(rf"^{_PREFIX}(?P<core>.*?){_SUFFIX}{_TAIL}$")


def _rx(core: str) -> re.Pattern:
    """A rule over the *core* of the utterance (politeness words already stripped by _FRAME)."""
    return re.compile(rf"^(?:{core})$")


_QUOTES_OPEN = "\"\u201c'\u2018\u00ab"
_QUOTES_CLOSE = "\"\u201d'\u2019\u00bb"

_SCROLL_AMOUNTS_EN = {
    "": SCROLL_DEFAULT, "the page": SCROLL_DEFAULT, "the screen": SCROLL_DEFAULT, "some": SCROLL_DEFAULT,
    "more": SCROLL_DEFAULT, "again": SCROLL_DEFAULT, "further": SCROLL_DEFAULT,
    "a page": SCROLL_PAGE, "one page": SCROLL_PAGE, "1 page": SCROLL_PAGE, "page": SCROLL_PAGE,
    "a screen": SCROLL_PAGE, "one screen": SCROLL_PAGE, "a screenful": SCROLL_PAGE,
    "half a page": 8, "half page": 8, "half a screen": 8,
    "a little": 2, "a little bit": 2, "a bit": 2, "slightly": 2, "a tiny bit": 2, "a touch": 2, "little": 2, "bit": 2,
    "a lot": 30, "far": 30, "way": 30, "lots": 30, "a long way": 30,
}
_SCROLL_AMOUNTS_VI = {
    "": SCROLL_DEFAULT, "duoi": SCROLL_DEFAULT, "tren": SCROLL_DEFAULT, "nua": SCROLL_DEFAULT,
    "them": SCROLL_DEFAULT, "tiep": SCROLL_DEFAULT, "them nua": SCROLL_DEFAULT, "tiep nua": SCROLL_DEFAULT,
    "mot trang": SCROLL_PAGE, "1 trang": SCROLL_PAGE, "ca trang": SCROLL_PAGE, "mot man hinh": SCROLL_PAGE,
    "1 man hinh": SCROLL_PAGE, "nua trang": 8, "nua man hinh": 8,
    "chut": 2, "mot chut": 2, "mot ti": 2, "ti": 2, "it": 2, "mot it": 2, "chut xiu": 2, "ti xiu": 2,
    "nhieu": 30, "nhieu hon": 30, "xa": 30,
}


def _amount(rest: str, table: dict[str, int], page_word: str) -> Optional[int]:
    rest = rest.strip()
    if rest in table:
        return table[rest]
    m = re.fullmatch(rf"(\d{{1,2}}) (?:{page_word})s?", rest)
    if m and 1 <= int(m[1]) <= 5:
        return SCROLL_PAGE * int(m[1])
    m = re.fullmatch(r"(\d{1,2}) (?:lines?|clicks?|dong)", rest)
    if m and 1 <= int(m[1]) <= SCROLL_MAX:
        return int(m[1])
    return None


def _scroll_dir(m: re.Match, table: dict[str, int], page_word: str, up_words: tuple[str, ...]) -> Optional[list]:
    amount = _amount(m["rest"] or "", table, page_word)
    if amount is None:
        return None
    clicks = min(amount, SCROLL_MAX)
    return [_scroll(clicks if m["dir"] in up_words else -clicks)]


def _page_dir(m: re.Match) -> list:
    return [_scroll(SCROLL_PAGE if m["dir"] == "up" else -SCROLL_PAGE)]


def _edge(top: bool) -> Callable[[re.Match], list]:
    return lambda m: [_scroll_edge(top)]


def _simple(*actions_factory: Callable[[], Any]) -> Callable[[re.Match], list]:
    return lambda m: [f() for f in actions_factory]


_BACK = lambda: _key("[", ("command",), "Going back", "Went back", "Đã quay lại", repeat=True)  # noqa: E731
_FORWARD = lambda: _key("]", ("command",), "Going forward", "Went forward", "Đã tiến tới", repeat=True)  # noqa: E731
_RELOAD = lambda: _key("r", ("command",), "Reloading the page", "Reloaded the page", "Đã tải lại trang")  # noqa: E731
_NEW_TAB = lambda: _key("t", ("command",), "Opening a new tab", "Opened a new tab", "Đã mở tab mới")  # noqa: E731
_CLOSE_TAB = lambda: _key("w", ("command",), "Closing this tab", "Closed the tab", "Đã đóng tab")  # noqa: E731
_NEXT_TAB = lambda: _key("tab", ("control",), "Next tab", "Switched to the next tab", "Đã sang tab tiếp theo", repeat=True)  # noqa: E731
_PREV_TAB = lambda: _key("tab", ("control", "shift"), "Previous tab", "Switched to the previous tab", "Đã sang tab trước", repeat=True)  # noqa: E731
_ZOOM_IN = lambda: _key("=", ("command",), "Zooming in", "Zoomed in", "Đã phóng to", repeat=True)  # noqa: E731
_ZOOM_OUT = lambda: _key("-", ("command",), "Zooming out", "Zoomed out", "Đã thu nhỏ", repeat=True)  # noqa: E731
_ZOOM_RESET = lambda: _key("0", ("command",), "Resetting the zoom", "Reset the zoom", "Đã đặt lại zoom")  # noqa: E731


def _click(button: str, double: bool) -> Callable[[re.Match], list]:
    def build(m: re.Match) -> list:
        word = "Double-clicking" if double else "Right-clicking" if button == "right" else "Clicking"
        done = "Double-clicked" if double else "Right-clicked" if button == "right" else "Clicked"
        args = {"x": None, "y": None, "button": button, "double": double}
        return [_act("mouse_click", args, f"{word} at the pointer", f"{done} at the pointer", "Đã nhấp chuột", dynamic="pointer")]
    return build


def _press(m: re.Match) -> Optional[list]:
    chord = _parse_chord(m["spec"])
    if chord is None:
        return None
    key, mods = chord
    shown = "+".join([*mods, key])
    return [_key(key, mods, f"Pressing {shown}", f"Pressed {shown}", f"Đã nhấn {shown}")]


def _quoted(m: re.Match, text: str, idx: list[int], folded_group: str, offset: int = 0) -> Optional[str]:
    start, end = (n + offset for n in m.span(folded_group))
    if start == end:
        return None
    return text[idx[start]: idx[end - 1] + 1]


def _clean_single_line(value: Optional[str], limit: int) -> Optional[str]:
    if value is None or not value.strip() or len(value) > limit:
        return None
    if any(unicodedata.category(c).startswith("C") for c in value):  # newline, tab, control: never typed here
        return None
    return value


# Patterns are on the folded text. Table order is irrelevant: patterns are mutually exclusive by shape.
_Q = rf"[{re.escape(_QUOTES_OPEN)}]"
_QE = rf"[{re.escape(_QUOTES_CLOSE)}]"
_TYPE_RX = _rx(rf"(?:type|write|go|nhap|danh) {_Q}(?P<txt>[^\n]+){_QE}")
_FIND_QUOTED_RX = _rx(rf"(?:find|tim) {_Q}(?P<txt>[^\n]+?){_QE}(?: (?:on|in) (?:this|the) page| tren trang(?: nay)?)?")
_FIND_PAGE_RX = _rx(r"(?:find|tim) (?P<txt>[^\n\"'\u201c\u201d\u2018\u2019]+?)(?: (?:on|in) (?:this|the) page| tren trang(?: nay)?)")

_RULES: list[tuple[re.Pattern, Callable[[re.Match], Optional[list]]]] = [
    # --- scrolling
    (_rx(r"scroll (?:the )?(?:page |screen |window )?(?P<dir>up|down)(?: (?P<rest>.+))?"),
     lambda m: _scroll_dir(m, _SCROLL_AMOUNTS_EN, "page|screen", ("up",))),
    (_rx(r"scroll (?:a|one) (?:page|screen) (?P<dir>up|down)"), _page_dir),
    (_rx(r"page (?P<dir>up|down)"), _page_dir),
    (_rx(r"cuon (?:trang |man hinh )?(?P<dir>len|xuong)(?: (?P<rest>.+))?"),
     lambda m: _scroll_dir(m, _SCROLL_AMOUNTS_VI, "trang|man hinh", ("len",))),
    (_rx(r"(?:scroll|go|jump|take me|back) to (?:the )?(?:very )?top(?: of (?:the |this )?page)?|(?:the )?top of (?:the |this )?page"
         r"|(?:len|ve|toi|den|cuon len|nhay len|nhay ve|cuon ve) (?:dau trang|tren cung)|cuon (?:len )?dau trang"), _edge(True)),
    (_rx(r"(?:scroll|go|jump|take me) to (?:the )?(?:very )?bottom(?: of (?:the |this )?page)?|(?:the )?bottom of (?:the |this )?page"
         r"|(?:xuong|ve|toi|den|cuon xuong|nhay xuong|cuon ve) (?:cuoi trang|duoi cung)|cuon (?:xuong )?cuoi trang"), _edge(False)),
    # --- browser history, tabs, zoom
    (_rx(r"(?:go |navigate )?back(?: a page| one page)?|go to the previous page|quay lai(?: trang truoc)?|tro lai|lui lai|quay ve|ve trang truoc"),
     _simple(_BACK)),
    (_rx(r"(?:go |navigate )?forward(?: a page| one page)?|tien toi|di toi trang sau"), _simple(_FORWARD)),
    (_rx(r"(?:reload|refresh)(?: (?:this |the )?(?:page|tab))?|(?:tai lai|lam moi)(?: trang| tab)?(?: nay)?"), _simple(_RELOAD)),
    (_rx(r"(?:(?:open|create|make) )?(?:a |another )?new tab|(?:(?:mo|tao|mo them) )?(?:mot )?tab moi|mo them (?:mot )?tab"),
     _simple(_NEW_TAB)),
    (_rx(r"close (?:this |the |current |my )?tab|(?:dong|tat) tab(?: nay| hien tai)?"), _simple(_CLOSE_TAB)),
    (_rx(r"(?:(?:go|switch|move) to )?(?:the )?next tab|tab (?:ke )?tiep(?: theo)?|tab sau|(?:chuyen )?(?:sang )?tab (?:tiep|sau|ke)(?: theo)?"),
     _simple(_NEXT_TAB)),
    (_rx(r"(?:(?:go|switch|move) to )?(?:the )?(?:previous|prev) tab|tab (?:phia )?truoc|(?:chuyen )?(?:sang )?tab truoc|tab ben trai"),
     _simple(_PREV_TAB)),
    (_rx(r"zoom in|phong to(?: len| trang)?|zoom len|tang zoom"), _simple(_ZOOM_IN)),
    (_rx(r"zoom out|thu nho(?: lai| trang)?|zoom nho|giam zoom"), _simple(_ZOOM_OUT)),
    (_rx(r"reset (?:the )?zoom|zoom reset|actual size|(?:normal|default) zoom|dat lai (?:zoom|kich thuoc)|zoom (?:mac dinh|binh thuong)|kich thuoc (?:that|thuc|binh thuong)"),
     _simple(_ZOOM_RESET)),
    # --- pointer
    (_rx(r"(?:left[ -]?)?click(?: (?:here|there|it|that|this|on it|on that|on this))?|click vao day|nhap chuot(?: trai)?|bam chuot|bam vao day|nhap vao day"),
     _click("left", False)),
    (_rx(r"double[ -]?click(?: (?:here|there|it|that|this))?|nhap dup(?: chuot)?|click dup|bam dup"), _click("left", True)),
    (_rx(r"right[ -]?click(?: (?:here|there|it|that|this))?|nhap chuot phai|click (?:chuot )?phai|bam chuot phai|chuot phai"), _click("right", False)),
    # --- keyboard
    (_rx(r"(?:press|hit|nhan|bam|an) (?:phim )?(?P<spec>.+)"), _press),
]


def _again_scale(core: str) -> Optional[float]:
    if re.fullmatch(r"(?:a )?(?:little|bit|touch)(?: bit)? more|(?:a )?(?:little|bit) (?:further|farther)|(?:them )?(?:mot )?(?:chut|ti|it)(?: xiu)?(?: nua)?|them chut nua|nua chut", core):
        return 0.5
    if re.fullmatch(r"(?:a lot|much|way|even|far) more|more and more|nhieu hon|them nhieu(?: hon)?|nua nhieu", core):
        return 2.0
    if re.fullmatch(r"again|once more|one more time|(?:do )?(?:it|that|this) again|repeat(?: that| it| this)?|more|further|farther|keep going"
                    r"|nua|nua di|them nua|lai nua|mot lan nua|lam lai(?: lan nua)?|tiep nua|cuon (?:tiep|nua|them)|do again", core):
        return 1.0
    return None


def _repeat(scale: float, mem: InstantMemory, now: float) -> Optional[list]:
    last = mem.last
    if last is None or now - mem.at > REPEAT_WINDOW or not getattr(last, "repeat", False):
        return None
    if last.tool == "mouse_scroll":
        clicks = int(last.args.get("clicks", 0))
        if not clicks:
            return None
        size = max(1, min(SCROLL_MAX, round(abs(clicks) * scale)))
        return [_scroll(size if clicks > 0 else -size)]
    if scale != 1.0:  # "a little more" of a zoom / tab switch is just one more
        pass
    return [replace(last, args=dict(last.args))]


def parse_instant(text: str, *, now: Optional[float] = None, memory: Optional[InstantMemory] = None) -> Optional[list]:
    """Actions for a whole-utterance instant command, or None (hand the request to the model)."""
    if not text or len(text) > 300:
        return None
    mem = memory or MEMORY
    when = time.monotonic() if now is None else now
    folded, idx, nfc = fold(text)
    folded = folded.strip()
    frame = _FRAME.match(folded) if folded else None
    if frame is None or not frame["core"]:
        return None
    core, offset = frame["core"], frame.start("core")
    # typing / finding keeps the user's exact characters, so match on the fold but slice the original
    for rx, kind in ((_TYPE_RX, "type"), (_FIND_QUOTED_RX, "find"), (_FIND_PAGE_RX, "find")):
        m = rx.match(core)
        if not m:
            continue
        value = _clean_single_line(_quoted(m, nfc, idx, "txt", offset), MAX_TYPED if kind == "type" else MAX_FIND)
        if value is None:
            return None
        if kind == "type":
            return [_act("type_text", {"text": value}, "Typing your text", "Typed your text", "Đã nhập chữ")]
        find = _key("f", ("command",), "Opening find", "Opened find", "Đã mở tìm kiếm")
        return [find, _act("type_text", {"text": value}, f"Finding \u201c{value[:30]}\u201d", "Searched this page", "Đã tìm trên trang")]
    for rx, build in _RULES:
        m = rx.match(core)
        if m:
            return build(m) or None
    scale = _again_scale(core)
    if scale is not None:
        return _repeat(scale, mem, when)
    return None


# ------------------------------------------------------------------------------- dynamic args

async def prepare_action(action: Any) -> dict:
    """Arguments for an action at the moment it runs. ``dynamic == "pointer"`` fills in the current
    pointer position; BroBuddy's own windows are never clicked, and an unreadable pointer refuses."""
    if getattr(action, "dynamic", "") != "pointer":
        return action.args
    import asyncio
    from brobuddy_core.tools import pointer
    where = pointer._mouse_location()
    if where is None:
        raise RuntimeError("I can't tell where the pointer is, so I did not click.")
    x, y = where
    try:
        covered = await asyncio.to_thread(pointer._brobuddy_on_top_at, x, y, pointer._brobuddy_pids())
    except Exception:
        raise RuntimeError("I can't tell whether the pointer is over a BroBuddy window, so I did not click.") from None
    if covered:
        raise RuntimeError("The pointer is over a BroBuddy window; BroBuddy never clicks its own UI.")
    return {**action.args, "x": int(round(x)), "y": int(round(y))}
