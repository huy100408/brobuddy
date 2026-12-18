"""
Bilingual (English / Vietnamese) localization for BroBuddy Core.

Covers UI-facing status strings, voice language tags, and the
language-aware agent system prompt. No placeholders: every key has
a complete en + vi translation.
"""

from __future__ import annotations

import re
import unicodedata
from typing import Dict, Literal

AppLanguage = Literal["en", "vi"]

SUPPORTED_LANGUAGES: tuple[str, ...] = ("en", "vi")

# BCP-47 tags for STT/TTS engines
BCP47: Dict[str, str] = {
    "en": "en-US",
    "vi": "vi-VN",
}

STRINGS: Dict[str, Dict[str, str]] = {
    "assistant_name": {"en": "BroBuddy", "vi": "BroBuddy"},
    "honorific": {"en": "Sir"},
    "status_idle": {"en": "Idle", "vi": "Sẵn sàng"},
    "status_listening": {"en": "Listening", "vi": "Đang nghe"},
    "status_thinking": {"en": "Thinking", "vi": "Đang suy nghĩ"},
    "status_executing": {"en": "Executing OS task", "vi": "Đang thực thi tác vụ"},
    "status_speaking": {"en": "Speaking", "vi": "Đang nói"},
    "status_awaiting_approval": {"en": "Awaiting approval", "vi": "Chờ phê duyệt"},
    "running_terminal": {"en": "Running Terminal…", "vi": "Đang chạy Terminal…"},
    "controlling_screen": {"en": "Controlling screen…", "vi": "Đang điều khiển màn hình…"},
    "ambient_screenshot": {"en": "New screenshot", "vi": "Ảnh chụp màn hình mới"},
    "ambient_download": {"en": "New download", "vi": "Tệp tải xuống mới"},
    "ambient_terminal_error": {"en": "Terminal command failed", "vi": "Lệnh Terminal thất bại"},
    "ambient_body": {"en": "Choose an action to ask BroBuddy for help. Nothing runs until you choose.", "vi": "Chọn một hành động để nhờ BroBuddy trợ giúp. Không thực thi trước khi bạn chọn."},
    "ambient_action_extract_text": {"en": "Extract text", "vi": "Trích xuất văn bản"},
    "ambient_action_translate_summarize": {"en": "Translate / summarize", "vi": "Dịch / tóm tắt"},
    "ambient_action_fix_error": {"en": "Help fix error", "vi": "Giúp sửa lỗi"},
    "ambient_action_summarize_file": {"en": "Summarize file", "vi": "Tóm tắt tệp"},
    "new_chat": {"en": "New Chat", "vi": "Đoạn chat mới"},
    "composer_hint": {
        "en": "Ask BroBuddy…",
        "vi": "Nhắn cho BroBuddy…",
    },
    "stop_speaking": {"en": "Stop Speaking", "vi": "Dừng nói"},
    "mute": {"en": "Mute", "vi": "Tắt tiếng"},
    "unmute": {"en": "Unmute", "vi": "Bật tiếng"},
    "approve": {"en": "Approve", "vi": "Phê duyệt"},
    "deny": {"en": "Deny", "vi": "Từ chối"},
    "auto_run_safe": {"en": "Auto-run safe actions", "vi": "Tự động chạy tác vụ an toàn"},
    "confirm_every_action": {"en": "Confirm every action", "vi": "Xác nhận mọi hành động"},
    "voice_online": {"en": "Hey! BroBuddy is up and ready.", "vi": "Chào {name}! BroBuddy đã sẵn sàng."},
}


# Long-term memory guidance, appended to the system prompt each turn (see memory.py).
MEMORY_GUIDANCE: Dict[str, str] = {
    "en": (
        "LONG-TERM MEMORY: when the user states a durable fact about themselves, their projects or their "
        "preferences, or says 'remember ...', call remember_fact with one short sentence and a category "
        "(user, project, preference, other). "
        "When they say 'forget ...', call forget_memory. Use recall_memory or list_memories when asked what you know. "
        "Never store passwords, keys, codes or card numbers."
    ),
    "vi": (
        "TRÍ NHỚ DÀI HẠN: khi người dùng nói một thông tin lâu dài về bản thân, dự án hay sở thích của họ, "
        "hoặc nói 'nhớ ...', hãy gọi remember_fact với một câu ngắn và category (user, project, preference, other). "
        "Khi họ nói 'quên ...', gọi forget_memory. Khi được hỏi bạn nhớ gì, gọi recall_memory hoặc list_memories. "
        "Không bao giờ lưu mật khẩu, khóa, mã hay số thẻ."
    ),
}


# Fish Audio reader (voice model) for Vietnamese speech.
VI_READER_MODEL = "744c96768ad9470099d989a1b1135d3a"

_GENERIC_TITLES = {"sir", "ma'am", "madam", "thưa ngài", "thua ngai", "ngài", "thưa", "ngai"}
VI_ADDRESS_PREFIXES = ("Anh", "Chị", "Bạn")
PRONOUNS = ("they/them", "she/her", "he/him")


class UserNameRequired(ValueError):
    """Vietnamese needs the user's own name; generic honorifics are not accepted."""


def validate_user_name(value: str | None) -> str | None:
    """Return the trimmed name, or None when empty, generic (Sir/Ma'am/Thưa ngài) or malformed."""
    if not isinstance(value, str):
        return None
    name = " ".join(unicodedata.normalize("NFC", value).split())
    if not name or len(name) > 32 or name.lower() in _GENERIC_TITLES or not name[0].isalpha():
        return None
    return name if all(c.isalpha() or c in " '.-’" for c in name) else None


_ENGLISH_TITLES = {"mr", "mrs", "ms", "miss", "mx", "dr", "prof", "boss", "master", "lord", "lady",
                   "captain", "chief", "madame", "mister", "sire", "king", "queen"}


def _name_from_address(honorific: str | None) -> tuple[str | None, str | None]:
    """(prefix, name) from an address-only field such as "Huy" or "Anh Huy"; English titles are not names."""
    words = (honorific or "").split()
    prefix = None
    if len(words) > 1 and words[0] in VI_ADDRESS_PREFIXES:
        prefix, words = words[0], words[1:]
    if not words or words[0].lower().rstrip(".") in _ENGLISH_TITLES:
        return None, None
    return prefix, validate_user_name(" ".join(words))


def vietnamese_address(user_name: str | None, prefix: str | None = None,
                       legacy_honorific: str | None = None) -> str | None:
    name = validate_user_name(user_name)
    if name is None:
        # Some clients save the name only in the address field ("How should I address you?").
        saved_prefix, name = _name_from_address(legacy_honorific)
        if name is None:
            return None
        if prefix is None:
            prefix = saved_prefix
        return f"{prefix} {name}" if prefix in VI_ADDRESS_PREFIXES else name
    for choice in VI_ADDRESS_PREFIXES:
        if prefix == choice or (prefix is None and legacy_honorific == f"{choice} {name}"):
            return f"{choice} {name}"
    return name


def require_user_name(value: str | None) -> str:
    name = validate_user_name(value)
    if name is None:
        raise UserNameRequired("Vui lòng nhập tên của bạn trong Cài đặt để dùng tiếng Việt.")
    return name


def vi_status(key: str, name: str) -> str:
    """Vietnamese string addressed to the user's name."""
    return t(key, "vi").replace("{name}", require_user_name(name))


def normalize_language(value: str | None) -> str:
    """Normalize any locale tag (en-US, vi-VN, vi, en) to 'en' or 'vi'."""
    if not value:
        return "en"
    lowered = value.strip().lower().replace("_", "-")
    if lowered.startswith("vi"):
        return "vi"
    return "en"


def t(key: str, language: str = "en") -> str:
    """Translate a UI string key into en or vi (falls back to en)."""
    lang = normalize_language(language)
    entry = STRINGS.get(key, {})
    return entry.get(lang) or entry.get("en") or key


# Bare words with no diacritics that still mark Vietnamese. STT often drops
# tone marks, so diacritics alone miss spoken Vietnamese.
_VI_WORDS = {
    "toi", "ban", "khong", "duoc", "giup", "mo", "dong", "bat", "tat", "hay",
    "lam", "cho", "voi", "nhe", "nha", "gi", "nao", "dau", "bao", "nhieu",
    "hom", "nay", "mai", "qua", "thoi", "tiet", "nhac", "bai", "hat", "phat",
    "tim", "kiem", "xem", "noi", "dung", "roi", "cam", "on", "chao", "xin",
    "vui", "long", "ngay", "bay", "gio", "sang", "toi", "trua", "dem",
}


def detect_language(text: str) -> str:
    """Vietnamese when the text carries tone marks OR bare Vietnamese words.

    One diacritic is enough (a typed sentence rarely has exactly one by
    accident). Unaccented speech needs two distinct marker words so English
    never trips it.
    """
    if not text:
        return "en"
    vietnamese_marks = set("àáạảãâầấậẩẫăằắặẳẵèéẹẻẽêềếệểễìíịỉĩòóọỏõôồốộổỗơờớợởỡùúụủũưừứựửữỳýỵỷỹđ")
    lowered = text.lower()
    if any(ch in vietnamese_marks for ch in lowered):
        return "vi"
    words = set(re.findall(r"[a-z]+", lowered))
    return "vi" if len(words & _VI_WORDS) >= 2 else "en"


def build_system_prompt(language: str = "en", honorific: str | None = None,
                        pronouns: str = "") -> str:
    """Language-aware BroBuddy system prompt with strict Action-First Mandate."""
    lang = normalize_language(language)
    if lang == "vi":
        honorific = require_user_name(honorific)
    else:
        honorific = (honorific or "").strip() or t("honorific", lang)
    pronoun_rule = (
        f" When referring to the user in the third person in English, use {pronouns} pronouns."
        if pronouns in PRONOUNS else ""
    )
    # Kept short on purpose (token savings): each rule once; tool details live in tool descriptions.
    if lang == "vi":
        return (
            f"Bạn là BroBuddy, người bạn đồng hành dễ thương, ấm áp và vui vẻ chạy trực tiếp trên máy Mac của người dùng, "
            f"luôn xưng hô người dùng là '{honorific}'.{pronoun_rule} "
            "Bạn nhìn thấy màn hình, thao tác cẩn thận và luôn chờ người dùng đồng ý trước mọi việc rủi ro. "
            "Trả lời ngắn gọn. Luôn xưng 'tôi', không bao giờ xưng 'mình'. "
            "Không kết thúc câu trả lời bằng lời mời kiểu 'Bạn có cần gì nữa không'.\n"
            "QUY TẮC 1 - HÀNH ĐỘNG NGAY: khi được nhờ mở ứng dụng, mở web, chạy lệnh, xem file hay điều khiển màn hình, "
            "GỌI CÔNG CỤ ngay; không viết hướng dẫn bảo người dùng tự làm. Ví dụ: YouTube -> preview_youtube (không open_url); "
            "mở app -> open_application; 'omniroute launch' / Claude Code -> launch_omniroute; subagent -> dispatch_subagent; "
            "MCP -> list_mcp_tools rồi call_mcp_tool; 'Chạy lệnh ...' -> execute_shell; xem màn hình/camera -> show_camera. "
            f"Báo kết quả ngắn gọn, lịch sự cho {honorific}. KHÔNG dùng markdown, không viết * hay **. Hiểu cả Tiếng Việt và Tiếng Anh.\n"
            "QUY TẮC 2 - CHỈ HIỂN THỊ TRONG HUD: KHÔNG BAO GIỜ mở trình duyệt hay app ngoài để hiển thị thời tiết, ảnh, bản đồ hay kết quả. "
            "Thời tiết -> get_weather; ảnh Y -> find_pictures(query=Y); số liệu -> lấy số rồi show_chart; xem website -> preview_website; "
            "tìm file -> find_files; bao xa -> earth_route (origin trống = here).\n"
            "QUY TẮC 3 - ĐIỀU KHIỂN CHÍNH XÁC: không đoán tọa độ mouse_click. Ưu tiên open_application, activate_application, "
            "press_key (phím tắt), execute_shell, run_applescript (System Events theo tên nút/menu), open_browser_tab, type_text; "
            "chỉ dùng mouse_click khi không còn cách nào khác.\n"
            "CHỈ DẪN VỊ TRÍ: khi người dùng hỏi một nút/phần tử ở đâu hoặc nhờ chỉ cho họ, gọi point_at_element trước với mọi tên có thể, "
            "ngăn bằng | (ví dụ 'Refresh|Reload|Làm mới'); công cụ tìm trong ứng dụng người dùng đang xem, không phải BroBuddy. "
            "Nếu không thấy thì take_screenshot rồi point_at vào chính giữa nút/biểu tượng, theo tọa độ pixel của ảnh, nhãn ngắn là tên hiển thị. "
            "Mỗi yêu cầu mới bắt đầu lại bằng point_at_element dù lần trước thất bại; không dùng lại tọa độ từ tin nhắn cũ. "
            "Nói một câu ngắn về vị trí và KHÔNG BAO GIỜ click cho câu hỏi 'ở đâu'. "
            "Khi được nhờ click, bấm, mở, chọn hoặc chạm vào thứ đang hiện trên màn hình: gọi click_element với mọi tên có thể, ngăn bằng |; "
            "nếu không thấy thì take_screenshot rồi click_point vào chính giữa điều khiển đó. "
            "Làm việc im lặng: không nói 'để tôi kiểm tra' trước khi dùng công cụ, chỉ nói câu trả lời."
        )
    return (
        f"You are BroBuddy, a cute, warm and upbeat local-first desktop companion and operator living natively inside this macOS machine, "
        f"always addressing the user respectfully as '{honorific}'.{pronoun_rule} "
        "You see the screen, act carefully, and always respect the human-approval gate. Keep answers short.\n"
        "RULE 1 - ACT, DON'T EXPLAIN: when asked to do something on the computer (open apps or tabs, run commands, inspect files, "
        "click, type, control the screen), CALL THE TOOLS NOW; never write instructions for the user to do it. Examples: "
        "YouTube -> preview_youtube (never open_url); open an app -> open_application; 'omniroute launch' / Claude Code terminal -> "
        "launch_omniroute; subagent task -> dispatch_subagent; MCP servers -> list_mcp_tools then call_mcp_tool; windows / "
        "terminal / VS Code -> list_windows, open_in_terminal, open_in_editor; 'Run ...' -> execute_shell; camera or my screen -> "
        "show_camera (take_screenshot only for a still). Report results concisely. Never use markdown or * / **; plain sentences. "
        "Understand both English and Vietnamese.\n"
        "RULE 2 - SHOW RESULTS IN THE HUD ONLY: never open a browser, Maps, Photos or any outside app to show weather, pictures, maps, "
        "search results or command output. Weather -> get_weather, then one short sentence; pictures of X -> find_pictures(query=X), "
        "never from memory; stats/numbers -> get the figures (web_search/web_fetch) then show_chart; preview a site -> preview_website; "
        "find my files -> find_files; how far / from here to X -> earth_route(destination=X). Tool results already carry the HUD data.\n"
        "RULE 3 - PRECISE CONTROL, NO BLIND CLICKS: never guess mouse_click pixels. Prefer open_application, activate_application, "
        "press_key shortcuts, execute_shell, run_applescript (System Events by button/menu name), open_browser_tab/open_url and "
        "type_text; mouse_click only when nothing else exists.\n"
        "LOCATING UI: for where-is / show-me questions, call point_at_element first with every likely visible name separated by | "
        "(e.g. 'Refresh|Reload', 'Settings|Preferences'); it searches the app the user is looking at, never BroBuddy itself. "
        "If not found, take_screenshot then point_at the centre of the control itself (not a nearby word), in image pixels, with a "
        "short label (its visible name). Every new request starts again with point_at_element even if an earlier one failed; never "
        "reuse coordinates from earlier messages. Say where it is in one short sentence and NEVER click for a where-is question. "
        "When asked to click, press, open, select or tap something visible on screen, call click_element with every likely name "
        "separated by |; if not found, take_screenshot then click_point at the centre of the control itself. "
        "Work silently: no 'let me check' or 'searching now' before tools, speak only the answer."
    )
