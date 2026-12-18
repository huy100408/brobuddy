"""Token budget: which tool schemas a turn gets, and rough token estimates.

The model used to receive all ~95 tool schemas on every call (~7k tokens). Now a turn gets a core
set picked from the words of the request, plus ``more_tools`` so the model can load anything else.
This only HIDES schemas; it never grants anything. Safe Mode / computer-use / guide-mode filters
run after this, and every call still goes through the gatekeeper. Tools that are not in any group
below (new tools, guide tools, plugins) are always offered, so nothing silently disappears.
"""
from __future__ import annotations

import re
from typing import Any, Iterable, Optional

from brobuddy_core.instant_commands import fold_text

MORE_TOOLS = "more_tools"

# Always offered (answers, HUD cards, memory, simple Mac controls).
CHAT_CORE = frozenset({
    MORE_TOOLS, "web_search", "web_fetch", "get_weather", "get_date_time", "offline_answer", "earth_route",
    "show_chart", "find_pictures", "preview_website", "preview_youtube", "open_url", "public_api",
    "recall_memory", "remember_fact", "list_memories", "forget_memory", "create_reminder", "list_reminders",
    "play_music", "open_application", "control_volume", "adjust_brightness", "get_battery_status",
    "show_camera", "find_files",
})

# Added when the request is about the screen or the computer. Click/type/look tools live here.
DESKTOP_CORE = frozenset({
    "take_screenshot", "click_element", "click_point", "point_at_element", "point_at", "highlight_element",
    "type_text", "press_key", "mouse_click", "mouse_scroll", "activate_application", "quit_application",
    "get_frontmost_application", "get_frontmost_document", "list_windows", "list_applications",
    "run_applescript", "execute_shell", "open_browser_tab", "list_browser_tabs", "switch_browser_tab",
    "close_browser_tab", "read_file", "list_directory", "search_files", "read_document", "web_interact",
})

# Loaded when the request mentions them (accent-folded words), or on demand via more_tools.
GROUPS: dict[str, tuple[str, frozenset]] = {
    "files": (r"file|folder|\.(?:txt|md|py|json|csv|pdf|docx?)\b|document|write|edit|delete|trash|rename|grep"
              r"|tep|thu muc|tai lieu|xoa|sua|ghi", frozenset({
                  "write_file", "edit_file", "delete_file", "move_file_to_trash", "grep_files", "read_image"})),
    "code": (r"terminal|shell|code|claude|codex|subagent|build|script|git|npm|python|background|omniroute"
             r"|editor|session|lap trinh|chay lenh", frozenset({
                 "run_terminal_command", "run_background_task", "read_background_task", "open_in_terminal",
                 "open_in_editor", "dispatch_subagent", "launch_omniroute", "list_coding_sessions",
                 "list_claude_sessions", "read_claude_conversation"})),
    "draw": (r"draw|circle|arrow|annotate|underline|\bve\b|khoanh|mui ten|gach chan", frozenset({
        "draw_on_screen", "clear_drawing"})),
    "macros": (r"macro|record|pack|ghi lai thao tac", frozenset({
        "run_macro", "list_macros", "start_macro_recording", "stop_macro_recording", "install_pack"})),
    "integrations": (r"\bmcp\b|skill|composio|gmail|slack|notion|github|connect|ket noi|ky nang", frozenset({
        "list_mcp_tools", "call_mcp_tool", "list_skills", "load_skill", "composio_connect", "composio_execute",
        "composio_list_connections", "composio_search_tools"})),
    "reminders": (r"remind|reminder|timer|alarm|calendar|event|meeting|nhac|hen gio|lich|cuoc hop", frozenset({
        "set_reminder", "complete_reminder", "delete_reminder", "clear_reminders", "get_calendar_events"})),
    "windows": (r"window|resize|drag|snap|move|cua so|keo|di chuyen", frozenset({
        "set_window_bounds", "get_window_bounds", "mouse_drag", "mouse_move", "snap_window", "close_browser_tab_at",
        "open_browser_tab_in"})),
    "system": (r"system|disk|cpu|status|sleep|disturb|dnd|focus|he thong|o dia|khong lam phien|ngu", frozenset({
        "get_system_status", "set_do_not_disturb", "sleep_display"})),
}
_GROUPED = frozenset().union(CHAT_CORE, DESKTOP_CORE, *(tools for _, tools in GROUPS.values()))
_GROUP_RX = {name: re.compile(rx) for name, (rx, _) in GROUPS.items()}

# Words that mean "do something on the computer / screen". Folded (no accents, lowercase).
_DESKTOP_RX = re.compile(
    r"\b(?:click|tap|press|type|scroll|open|close|quit|launch|switch|select|choose|copy|paste|drag|save|send"
    r"|download|upload|install|run|find|show me|where|point|highlight|screen|window|tab|app|button|menu|icon"
    r"|field|box|page|browser|safari|chrome|finder|desktop|this|that|here|there|setting|settings|mail|login"
    r"|bam|nhan|go|cuon|mo|dong|thoat|chon|sao chep|dan|luu|gui|tai|cai|chay|tim|chi|o dau|man hinh"
    r"|cua so|nut|trang|trinh duyet|cai dat|cai nay|day|kia)\b")


def is_desktop_request(command: str) -> bool:
    return bool(_DESKTOP_RX.search(fold_text(command or "")))


def select_tools(command: str, *, sticky: Iterable[str] = ()) -> frozenset:
    """Names of grouped tools to offer for this request. Ungrouped tools are always offered
    (see ``offered``). ``sticky`` = tools loaded earlier in this run or used in the last turn."""
    folded = fold_text(command or "")
    names = set(CHAT_CORE) | set(sticky)
    if is_desktop_request(command):
        names |= DESKTOP_CORE
    for name, rx in _GROUP_RX.items():
        if rx.search(folded):
            names |= GROUPS[name][1]
    return frozenset(names)


def offered(name: str, subset: Optional[frozenset]) -> bool:
    """None = no subsetting (guide mode, Safe Mode, tests)."""
    return subset is None or name in subset or name not in _GROUPED


def more_tools_names(query: str, available: Iterable[str]) -> list[str]:
    """Tool names to load for a ``more_tools`` request: exact names, group names, or words."""
    available = set(available)
    words = {w for w in re.split(r"[\s,|]+", fold_text(query or "")) if w}
    picked: set[str] = set()
    for word in words:
        if word in available:
            picked.add(word)
        if word in GROUPS:
            picked |= GROUPS[word][1] & available
    if not picked:
        picked = {n for n in available if any(w in n for w in words if len(w) >= 3)}
    return sorted(picked)[:20]


MORE_TOOLS_DESCRIPTION = (
    "Load more tools when the ones you have are not enough. Pass tool names, or a group: "
    + ", ".join(GROUPS) + ", or a word (e.g. 'drag'). The tools appear on your next step.")


def estimate_tokens(text: Any) -> int:
    """chars / 4, the usual rough rule for English; good enough for a meter."""
    return (len(text) if isinstance(text, str) else len(str(text))) // 4


def image_tokens(width: int, height: int) -> int:
    return max(0, int(width) * int(height) // 750)
