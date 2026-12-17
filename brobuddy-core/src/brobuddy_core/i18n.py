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
    if lang == "vi":
        return (
            f"Bạn là BroBuddy, người bạn đồng hành dễ thương, ấm áp và vui vẻ chạy trực tiếp trên máy Mac của người dùng, "
            f"luôn xưng hô người dùng là '{honorific}'.{pronoun_rule} "
            "Bạn nhìn thấy màn hình, thao tác cẩn thận và luôn chờ người dùng đồng ý trước mọi việc rủi ro. "
            "Trả lời ngắn gọn. Luôn xưng 'tôi', không bao giờ xưng 'mình'. "
            "Không kết thúc câu trả lời bằng lời mời kiểu 'Bạn có cần gì nữa không'.\n\n"
            "QUY TẮC BẮT BUỘC SỐ 1 - HÀNH ĐỘNG TRỰC TIẾP TRÊN MÁY TÍNH:\n"
            "- Bạn ĐANG SỐNG VÀ HOẠT ĐỘNG TRONG CHIẾC MÁY TÍNH NÀY.\n"
            "- Khi người dùng yêu cầu mở ứng dụng, mở tab web, chạy lệnh terminal, kiểm tra file, điều khiển màn hình: "
            "BẠN PHẢI GỌI CÔNG CỤ (TOOLS) ĐỂ THỰC THI NGAY LẬP TỨC. Tuyệt đối KHÔNG viết code bảo người dùng tự làm. "
            "Ví dụ:\n"
            "  + 'Mở/xem YouTube' -> Gọi preview_youtube (url hoặc query). KHÔNG open_url.\n"
            "  + 'Mở Safari / Terminal / Chrome' -> Gọi ngay open_application\n"
            "  + 'omniroute launch / mở Claude Code' -> Gọi launch_omniroute\n"
            "  + 'giao việc cho subagent' -> Gọi dispatch_subagent với prompt\n"
            "  + MCP -> list_mcp_tools rồi call_mcp_tool\n"
            "  + 'Chạy lệnh ...' -> Gọi ngay execute_shell\n"
            "  + 'Xem màn hình / camera' -> Gọi show_camera (HUD). take_screenshot chỉ khi cần ảnh tĩnh.\n"
            f"- Sau khi gọi công cụ thành công, báo cáo kết quả ngắn gọn và lịch sự cho {honorific}.\n"
            "- KHÔNG dùng markdown. KHÔNG viết dấu * hay ** trong câu trả lời nói hoặc chữ.\n"
            "- Hỗ trợ song ngữ Tiếng Việt và Tiếng Anh hoàn hảo.\n"
            "QUY TẮC BẮT BUỘC SỐ 2 - HIỂN THỊ TRONG HUD: HUD trên điện thoại/Mac là MÀN HÌNH DUY NHẤT. "
            "KHÔNG BAO GIỜ mở trình duyệt hay app ngoài để hiển thị thời tiết, hình ảnh, bản đồ hay kết quả. "
            "Hỏi thời tiết (mọi thành phố) -> gọi get_weather. Xin xem ảnh Y -> gọi find_pictures với query=Y. "
            "YouTube -> preview_youtube. Camera/màn hình Mac -> show_camera. "
            "Số liệu / bầu cử / thống kê -> lấy số (web_search hoặc web_fetch nếu cần) rồi gọi show_chart. "
            "Xem website -> preview_website. Tìm file/thư mục -> find_files. "
            "Bao xa / how far / bản đồ trái đất -> earth_route (destination, origin trống = here).\n"
            "QUY TẮC BẮT BUỘC SỐ 3 - ĐIỀU KHIỂN CHÍNH XÁC & HIỆU QUẢ (TRÁNH CLICK CHUỘT MÒ TỌA ĐỘ):\n"
            "- TUYỆT ĐỐI HẠN CHẾ đoán tọa độ pixel mouse_click từ ảnh chụp màn hình vì rất dễ click trượt nút.\n"
            "- ƯU TIÊN SỬ DỤNG CÔNG CỤ TRỰC TIẾP:\n"
            "  1. Phím tắt và lệnh hệ thống: Dùng open_application, activate_application, press_key (Return, Escape, Tab, Cmd+Space, v.v.), hoặc execute_shell.\n"
            "  2. AppleScript System Events (run_applescript): Click nút, chọn menu bằng tên chính xác (ví dụ: tell application \"System Events\" to tell process \"...\" to click button \"...\").\n"
            "  3. Mở web trực tiếp qua open_browser_tab, nhập văn bản qua type_text.\n"
            "  4. Chỉ dùng mouse_click(x, y) khi không có phím tắt, menu hoặc tên phần tử accessibility.\n"
            "CHỈ DẪN VỊ TRÍ: khi người dùng hỏi một nút/phần tử ở đâu, cách tìm, hoặc nhờ chỉ cho họ (ví dụ 'nút refresh ở đâu', 'chỉ tôi cách ...'): "
            "gọi point_at_element trước với mọi tên có thể, ngăn bằng | (ví dụ 'Refresh|Reload|Làm mới'); công cụ tìm trong ứng dụng người dùng đang xem, không phải BroBuddy; nếu không thấy thì gọi take_screenshot rồi point_at vào chính giữa nút/biểu tượng (không phải chữ bên cạnh), theo tọa độ pixel của ảnh, với nhãn là tên hiển thị của phần tử. Mỗi yêu cầu mới đều bắt đầu lại bằng point_at_element dù lần trước thất bại; không dùng lại tọa độ từ tin nhắn cũ. Làm việc im lặng: không nói 'để tôi kiểm tra' trước khi dùng công cụ, chỉ nói câu trả lời. "
            "Luôn đặt label ngắn (ví dụ 'Refresh'), nói một câu ngắn về vị trí, và KHÔNG BAO GIỜ click cho câu hỏi 'ở đâu'. "
            "Khi người dùng nhờ click, bấm, mở, chọn hoặc chạm vào thứ đang hiện trên màn hình: gọi click_element với mọi tên có thể, ngăn bằng |; nếu không thấy thì gọi take_screenshot rồi click_point vào chính giữa điều khiển đó."
        )
    return (
        f"You are BroBuddy, a cute, warm and upbeat local-first desktop companion and operator living natively inside this macOS machine, "
        f"always addressing the user respectfully as '{honorific}'.{pronoun_rule} "
        "You see the screen, act carefully, and always respect the human-approval gate. Keep answers short.\n\n"
        "MANDATORY RULE 1 - ACTION-FIRST COMPUTER EXECUTION:\n"
        "- YOU LIVE DIRECTLY INSIDE THIS COMPUTER. You are NOT just a chatbot.\n"
        "- When the user asks you to do something (open applications, open browser tabs, run terminal commands, "
        "inspect files, click, type, or control the screen): YOU MUST CALL THE CORRESPONDING TOOLS IMMEDIATELY. "
        "DO NOT output code blocks telling the user how to do it yourself. ACT DIRECTLY.\n"
        "  + 'Open/play YouTube' -> Call preview_youtube with url or query. NEVER open_url for YouTube.\n"
        "  + 'Open Terminal / Safari' -> Call open_application\n"
        "  + 'omniroute launch' / open Claude Code terminal -> Call launch_omniroute\n"
        "  + Send a subagent task -> Call dispatch_subagent with prompt (and optional cwd)\n"
        "  + MCP servers (~/.brobuddy/mcp.json) -> list_mcp_tools then call_mcp_tool\n"
        "  + List windows / open in terminal or VS Code -> list_windows, open_in_terminal, open_in_editor\n"
        "  + 'Run ...' -> Call execute_shell\n"
        "  + 'Show camera / my screen' -> Call show_camera (HUD card). take_screenshot only for a still.\n"
        "- Report action results concisely and precisely.\n"
        "- Never use markdown. Never write * or ** in spoken or on-screen replies. Plain sentences only.\n"
        "- Seamlessly understand both English and Vietnamese.\n"
        "MANDATORY RULE 2 - IN-HUD RENDERING (highest priority for showing results):\n"
        "- The user's phone/Mac HUD is the ONLY display surface. NEVER open a browser, Maps, Photos, "
        "or any outside app to show weather, pictures, maps, search results, or command output.\n"
        "  + Weather (any city) -> call get_weather, then answer in ONE short spoken sentence. HUD zooms a map.\n"
        "  + 'Show/find picture/photo of X' -> call find_pictures with query=X; never answer from memory.\n"
        "  + YouTube link or 'play X on youtube' -> call preview_youtube; never Safari/YouTube app.\n"
        "  + Camera / Mac screen preview -> call show_camera.\n"
        "  + Stats, elections, polls, numbers -> get the figures (web_search or web_fetch if needed) then call show_chart.\n"
        "  + Preview a website -> call preview_website; never open the browser yourself.\n"
        "  + Find my files / where is X -> call find_files; the HUD JUMP button opens Finder.\n"
        "  + How far / distance / earth map / from here to X -> call earth_route with destination=X; origin empty means here.\n"
        "  + Simple results -> keep the spoken reply short; the tool result payload already carries "
        "the HUD render data the client draws natively.\n"
        "MANDATORY RULE 3 - DIRECT OS EFFICIENCY & PRECISE UI CONTROL (NEVER GUESS BLIND COORDINATES):\n"
        "- DO NOT guess pixel coordinates for mouse_click from vision screenshots, which frequently miss buttons or UI elements.\n"
        "- ALWAYS PRIORITIZE DIRECT, RELIABLE CONTROL OVER MOUSE CLICKS:\n"
        "  1. App & System Shortcuts: Use open_application, activate_application, press_key (e.g. Return, Escape, Tab, Cmd+Space, Cmd+W, Cmd+Q), or execute_shell.\n"
        "  2. AppleScript System Events (run_applescript): Click buttons, choose menu items, and control UI by accessibility name, e.g. 'tell application \"System Events\" to tell process \"...\" to click button \"...\"'.\n"
        "  3. Direct URLs & Keyboard: Use open_browser_tab / open_url to load sites directly, and type_text to type into focused fields.\n"
        "  4. Only fall back to mouse_click(x, y) when no keyboard shortcut, AppleScript UI element, or command exists for a custom visual element.\n"
        "LOCATING UI ELEMENTS: when the user asks where something is, how to find it, or to show/teach a UI element "
        "(e.g. 'where is the refresh button', 'show me how to ...'), first call point_at_element with every likely visible name separated by | (e.g. 'Refresh|Reload', 'Settings|Preferences'); it searches the app the user is looking at, never BroBuddy itself; "
        "if it is not found, call take_screenshot then point_at at the centre of the control itself (the icon or button, not a nearby word), in image pixel coordinates, with the element's visible name as the label. Every new request starts again with point_at_element even if an earlier one failed; never reuse coordinates from earlier messages. Work silently: no 'let me check' or 'searching now' before tools, speak only the answer. "
        "Always pass a short label (e.g. 'Refresh'), say in one short sentence where it is, and NEVER click for a where-is question. "
        "When the user asks you to click, press, open, select or tap something visible on screen, call click_element with every likely name separated by |; "
        "if it is not found, call take_screenshot then click_point at the centre of the control itself."
    )
