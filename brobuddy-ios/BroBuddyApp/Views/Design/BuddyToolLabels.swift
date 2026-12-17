#if os(macOS)
import Foundation

/// The one place tool names become friendly words (island, chat chips, menu bar).
/// Raw snake_case names never reach the user; they may only appear in a `.help` tooltip.
enum BuddyToolLabel {
    enum Phase { case running, done, failed }

    /// Icon + running / done / failed text, English then Vietnamese.
    struct Words {
        let icon: String
        let en: (String, String, String)
        let vi: (String, String, String)
    }

    /// "TOOL // GET_CALENDAR_EVENTS" -> "get_calendar_events"; "" when the title has no tool part.
    static func toolName(from title: String) -> String {
        guard let range = title.range(of: "//") else { return "" }
        return title[range.upperBound...].trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// Feed item kind -> phase; nil for items that are not tool steps.
    static func phase(of item: HUDFeedItem) -> Phase? {
        switch item.kind {
        case .toolCall: return .running
        case .toolResult: return .done
        case .error: return toolName(from: item.title).isEmpty ? nil : .failed
        default: return nil
        }
    }

    static func text(for tool: String, _ phase: Phase, vi: Bool) -> String {
        let w = words(for: tool)
        let t = vi ? w.vi : w.en
        switch phase {
        case .running: return t.0
        case .done: return t.1
        case .failed: return t.2
        }
    }

    static func text(for item: HUDFeedItem, vi: Bool) -> String? {
        phase(of: item).map { text(for: toolName(from: item.title), $0, vi: vi) }
    }

    static func icon(for tool: String) -> String { words(for: tool).icon }

    static func words(for tool: String) -> Words {
        let name = tool.lowercased()
        if let key = exact[name] ?? keyword(name), let w = groups[key] { return w }
        return generic
    }

    static let generic = Words(icon: "wand.and.stars",
                               en: ("Working on it…", "All done", "That didn't work"),
                               vi: ("Đang làm đây…", "Xong rồi", "Chưa làm được"))

    /// Every tool the server registers (brobuddy-core tools + server), by group.
    static let exact: [String: String] = {
        let table: [String: [String]] = [
            "screen": ["take_screenshot", "screen_capture", "read_image"],
            "calendar": ["get_calendar_events"],
            "reminder": ["set_reminder", "list_reminders", "complete_reminder"],
            "weather": ["get_weather"],
            "time": ["get_date_time"],
            "search": ["web_search", "public_api"],
            "page": ["web_fetch", "web_interact", "preview_website"],
            "video": ["preview_youtube"],
            "open": ["open_application", "activate_application", "open_url", "open_browser_tab",
                     "open_in_editor", "open_in_terminal", "launch_omniroute"],
            "close": ["quit_application", "close_browser_tab"],
            "mac": ["click_element", "click_point", "mouse_click", "mouse_drag", "mouse_move", "mouse_scroll",
                    "press_key", "run_applescript", "set_window_bounds", "snap_window"],
            "type": ["type_text"],
            "point": ["point_at", "point_at_element", "draw_on_screen", "highlight_element", "clear_drawing"],
            "setting": ["adjust_brightness", "control_volume", "set_do_not_disturb", "sleep_display"],
            "status": ["get_battery_status", "get_system_status", "list_applications", "get_frontmost_application",
                       "list_windows", "get_window_bounds"],
            "files": ["read_file", "list_directory", "find_files", "grep_files", "search_files"],
            "edit": ["write_file", "edit_file"],
            "trash": ["delete_file", "move_file_to_trash"],
            "pictures": ["find_pictures"],
            "command": ["execute_shell", "run_terminal_command", "run_background_task", "read_background_task", "run_bash"],
            "music": ["play_music"],
            "remember": ["remember_fact"],
            "recall": ["recall_memory", "list_memories"],
            "forget": ["forget_memory"],
            "chart": ["show_chart"],
            "camera": ["show_camera"],
            "route": ["earth_route"],
            "macro": ["run_macro", "list_macros", "start_macro_recording", "stop_macro_recording", "install_pack"],
            "skill": ["load_skill", "list_skills", "list_mcp_tools", "call_mcp_tool", "dispatch_subagent"],
            "apps": ["composio_connect", "composio_execute", "composio_list_connections", "composio_search_tools"],
            "coding": ["list_claude_sessions", "read_claude_conversation", "list_coding_sessions"],
            "answer": ["offline_answer"],
        ]
        var map: [String: String] = [:]
        for (group, names) in table { for n in names { map[n] = group } }
        return map
    }()

    /// Unknown names (MCP and plug-in tools): best guess from the words in the name.
    private static func keyword(_ n: String) -> String? {
        let rules: [(String, [String])] = [
            ("calendar", ["calendar", "event"]), ("weather", ["weather"]), ("reminder", ["reminder"]),
            ("screen", ["screen", "screenshot", "observe"]), ("search", ["search", "web", "browse"]),
            ("command", ["shell", "bash", "terminal", "command"]), ("music", ["music", "spotify", "song"]),
            ("pictures", ["image", "picture", "photo"]), ("recall", ["memory", "remember"]), ("macro", ["macro"]),
            ("files", ["file", "folder", "directory"]), ("mac", ["click", "mouse", "key", "window"]),
            ("open", ["open", "url", "launch"]), ("type", ["type"]),
        ]
        return rules.first { $0.1.contains { n.contains($0) } }?.0
    }

    static let groups: [String: Words] = [
        "screen": Words(icon: "eye.fill",
                        en: ("Looking at your screen", "Took a look at your screen", "Couldn't see your screen"),
                        vi: ("Đang xem màn hình", "Đã xem màn hình xong", "Không xem được màn hình")),
        "calendar": Words(icon: "calendar",
                          en: ("Checking your calendar", "Calendar checked", "Couldn't check your calendar"),
                          vi: ("Đang xem lịch của bạn", "Đã xem lịch xong", "Không xem được lịch của bạn")),
        "reminder": Words(icon: "checklist",
                          en: ("Sorting your reminders", "Reminders sorted", "Couldn't update your reminders"),
                          vi: ("Đang xem lời nhắc", "Lời nhắc xong rồi", "Không cập nhật được lời nhắc")),
        "weather": Words(icon: "cloud.sun.fill",
                         en: ("Checking the weather", "Weather checked", "Couldn't get the weather"),
                         vi: ("Đang xem thời tiết", "Đã xem thời tiết xong", "Không xem được thời tiết")),
        "time": Words(icon: "clock.fill",
                      en: ("Checking the time", "Got the time", "Couldn't check the time"),
                      vi: ("Đang xem giờ", "Đã xem giờ xong", "Không xem được giờ")),
        "search": Words(icon: "magnifyingglass",
                        en: ("Searching the web", "Search done", "Couldn't search the web"),
                        vi: ("Đang tìm trên mạng", "Đã tìm xong", "Không tìm được trên mạng")),
        "page": Words(icon: "safari.fill",
                      en: ("Reading a web page", "Page read", "Couldn't open that page"),
                      vi: ("Đang đọc trang web", "Đã đọc xong trang web", "Không mở được trang web")),
        "video": Words(icon: "play.rectangle.fill",
                       en: ("Finding a video", "Video ready", "Couldn't load the video"),
                       vi: ("Đang tìm video", "Video sẵn sàng rồi", "Không tải được video")),
        "open": Words(icon: "arrow.up.forward.app.fill",
                      en: ("Opening it for you", "Opened it", "Couldn't open it"),
                      vi: ("Đang mở cho bạn", "Đã mở xong", "Không mở được")),
        "close": Words(icon: "xmark.app.fill",
                       en: ("Closing it", "Closed it", "Couldn't close it"),
                       vi: ("Đang đóng lại", "Đã đóng xong", "Không đóng được")),
        "mac": Words(icon: "cursorarrow.click",
                     en: ("Using your Mac", "Done on your Mac", "Couldn't do that on your Mac"),
                     vi: ("Đang thao tác trên Mac", "Đã thao tác xong", "Không thao tác được trên Mac")),
        "type": Words(icon: "keyboard.fill",
                      en: ("Typing for you", "Typed it", "Couldn't type that"),
                      vi: ("Đang gõ giúp bạn", "Đã gõ xong", "Không gõ được")),
        "point": Words(icon: "hand.point.up.left.fill",
                       en: ("Showing you where", "Pointed it out", "Couldn't point it out"),
                       vi: ("Đang chỉ cho bạn xem", "Đã chỉ xong", "Không chỉ ra được")),
        "setting": Words(icon: "slider.horizontal.3",
                         en: ("Changing a setting", "Setting changed", "Couldn't change that setting"),
                         vi: ("Đang chỉnh cài đặt", "Đã chỉnh xong", "Không chỉnh được cài đặt")),
        "status": Words(icon: "laptopcomputer",
                        en: ("Checking your Mac", "Mac checked", "Couldn't check your Mac"),
                        vi: ("Đang kiểm tra máy Mac", "Đã kiểm tra xong", "Không kiểm tra được máy Mac")),
        "files": Words(icon: "doc.text.fill",
                       en: ("Looking through your files", "Files checked", "Couldn't read those files"),
                       vi: ("Đang xem tệp của bạn", "Đã xem tệp xong", "Không đọc được tệp")),
        "edit": Words(icon: "square.and.pencil",
                      en: ("Editing a file", "File saved", "Couldn't save the file"),
                      vi: ("Đang sửa tệp", "Đã lưu tệp", "Không lưu được tệp")),
        "trash": Words(icon: "trash.fill",
                       en: ("Tidying up files", "Files tidied", "Couldn't remove that file"),
                       vi: ("Đang dọn tệp", "Đã dọn tệp xong", "Không xoá được tệp")),
        "pictures": Words(icon: "photo.fill",
                          en: ("Finding pictures", "Found some pictures", "Couldn't find pictures"),
                          vi: ("Đang tìm ảnh", "Đã tìm ảnh xong", "Không tìm được ảnh")),
        "command": Words(icon: "terminal.fill",
                         en: ("Running a command", "Command finished", "The command didn't work"),
                         vi: ("Đang chạy lệnh", "Đã chạy lệnh xong", "Lệnh chạy không thành công")),
        "music": Words(icon: "music.note",
                       en: ("Putting on some music", "Music's on", "Couldn't play music"),
                       vi: ("Đang mở nhạc", "Nhạc lên rồi", "Không mở được nhạc")),
        "remember": Words(icon: "brain.head.profile",
                          en: ("Remembering that", "Saved to memory", "Couldn't remember that"),
                          vi: ("Đang ghi nhớ", "Đã ghi nhớ", "Không ghi nhớ được")),
        "recall": Words(icon: "brain.head.profile",
                        en: ("Thinking back", "Remembered", "Couldn't recall that"),
                        vi: ("Đang nhớ lại", "Đã nhớ ra", "Không nhớ ra được")),
        "forget": Words(icon: "eraser.fill",
                        en: ("Forgetting that", "Forgotten", "Couldn't forget that"),
                        vi: ("Đang xoá khỏi trí nhớ", "Đã quên rồi", "Không xoá được")),
        "chart": Words(icon: "chart.bar.fill",
                       en: ("Drawing a chart", "Chart ready", "Couldn't draw the chart"),
                       vi: ("Đang vẽ biểu đồ", "Biểu đồ xong rồi", "Không vẽ được biểu đồ")),
        "camera": Words(icon: "camera.fill",
                        en: ("Opening the camera", "Camera's on", "Couldn't open the camera"),
                        vi: ("Đang mở camera", "Camera đã bật", "Không mở được camera")),
        "route": Words(icon: "map.fill",
                       en: ("Finding the way", "Route ready", "Couldn't find a route"),
                       vi: ("Đang tìm đường", "Đã tìm được đường", "Không tìm được đường")),
        "macro": Words(icon: "record.circle",
                       en: ("Running a macro", "Macro done", "The macro didn't work"),
                       vi: ("Đang chạy macro", "Macro chạy xong", "Macro chạy không được")),
        "skill": Words(icon: "sparkles",
                       en: ("Getting a helper ready", "Helper's done", "The helper got stuck"),
                       vi: ("Đang nhờ trợ thủ", "Trợ thủ làm xong rồi", "Trợ thủ bị kẹt")),
        "apps": Words(icon: "link",
                      en: ("Connecting to your apps", "Apps connected", "Couldn't reach your apps"),
                      vi: ("Đang kết nối ứng dụng", "Đã kết nối xong", "Không kết nối được ứng dụng")),
        "coding": Words(icon: "chevron.left.forwardslash.chevron.right",
                        en: ("Checking your coding sessions", "Sessions checked", "Couldn't open your coding sessions"),
                        vi: ("Đang xem phiên lập trình", "Đã xem xong", "Không mở được phiên lập trình")),
        "answer": Words(icon: "lightbulb.fill",
                        en: ("Thinking it through", "Got an answer", "Couldn't work it out"),
                        vi: ("Đang suy nghĩ", "Nghĩ ra rồi", "Chưa nghĩ ra được")),
    ]
}
#endif
