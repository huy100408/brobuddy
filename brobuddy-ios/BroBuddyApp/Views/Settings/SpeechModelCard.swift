#if os(macOS)
import SwiftUI

/// Settings › Speech: which on-device Whisper model turns the user's voice into text.
@MainActor
final class SpeechModelPicker: ObservableObject {
    @Published private(set) var selected: WhisperModelChoice
    @Published private(set) var active: WhisperModelChoice
    @Published private(set) var installed: Set<WhisperModelChoice>
    @Published private(set) var downloading: WhisperModelChoice?
    @Published private(set) var done: Int64 = 0
    @Published private(set) var failed = false
    @Published private(set) var hasSavedChoice: Bool

    private let store: WhisperModelStore
    private let reload: () -> Void

    /// `reload` loads the newly active model; the old one serves until then.
    init(store: WhisperModelStore = .live, reload: @escaping () -> Void = { Task { _ = await WhisperEngine.shared.prepare() } }) {
        self.store = store
        self.reload = reload
        selected = store.selected
        active = store.active
        installed = Set(WhisperModelChoice.allCases.filter(store.isInstalled))
        hasSavedChoice = store.hasSavedChoice
    }

    /// Existing users stay on Medium until they pick; tell them something better exists.
    var showsUpgradeNudge: Bool {
        !hasSavedChoice && active == .medium && WhisperModelChoice.defaultChoice != .medium && downloading == nil
    }

    var fraction: Double {
        guard let downloading else { return 0 }
        return min(1, Double(done) / Double(downloading.bytes))
    }

    func pick(_ choice: WhisperModelChoice) {
        guard downloading == nil else { return }
        try? store.select(choice)
        selected = choice
        hasSavedChoice = true
        failed = false
        if installed.contains(choice) { activate(); return }
        downloading = choice
        done = WhisperEngine.job(choice, store: store).resumableBytes
        Task {
            let ok = await WhisperEngine.download(choice) { done, _ in
                Task { @MainActor in self.done = done }
            }
            downloading = nil
            failed = !ok
            if ok { installed.insert(choice) }
            activate()
        }
    }

    private func activate() {
        active = store.active
        reload()
    }

    #if DEBUG
    func snapshot(selected: WhisperModelChoice, active: WhisperModelChoice, installed: Set<WhisperModelChoice>,
                  downloading: WhisperModelChoice? = nil, done: Int64 = 0, saved: Bool = true) {
        self.selected = selected; self.active = active; self.installed = installed
        self.downloading = downloading; self.done = done; hasSavedChoice = saved
    }
    #endif
}

/// Owns the picker for Settings (the card itself takes one, so snapshots can pose it).
struct SpeechModelSettings: View {
    let vi: Bool
    @StateObject private var picker = SpeechModelPicker()
    var body: some View { SpeechModelCard(picker: picker, vi: vi) }
}

struct SpeechModelCard: View {
    @ObservedObject var picker: SpeechModelPicker
    let vi: Bool

    private func t(_ en: String, _ vn: String) -> String { Phase4.tr(vi, en, vn) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(t("Voice recognition on this Mac", "Nhận dạng giọng nói trên máy Mac"))
                .font(Buddy.display(15, .bold)).foregroundStyle(Buddy.ink)
            Text(t("Turns what you say into text, right here. Your voice never leaves this Mac.",
                   "Chuyển lời bạn nói thành chữ ngay trên máy. Giọng nói không rời khỏi máy Mac."))
                .font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft).fixedSize(horizontal: false, vertical: true)
            if picker.showsUpgradeNudge { nudge }
            ForEach(WhisperModelChoice.allCases, id: \.self) { row($0) }
            if picker.failed {
                Text(t("The download did not finish. Check your internet and try again. It picks up where it stopped.",
                       "Tải chưa xong. Kiểm tra mạng rồi thử lại, tải sẽ tiếp tục từ chỗ dừng."))
                    .font(Buddy.text(12)).foregroundStyle(Buddy.coral)
            }
        }
        .accessibilityIdentifier("speechModelCard")
    }

    private var nudge: some View {
        let turbo = WhisperModelChoice.defaultChoice
        return HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(Buddy.accent)
            Text(t("Better voice recognition available: \(title(turbo)) · \(turbo.sizeDescription)",
                   "Có bản nhận dạng giọng nói tốt hơn: \(title(turbo)) · \(turbo.sizeDescription)"))
                .font(Buddy.text(12, .semibold)).foregroundStyle(Buddy.ink)
            Spacer(minLength: 0)
            Button { picker.pick(turbo) } label: {
                Text(t("Get it", "Tải về")).font(Buddy.text(12, .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .background(Capsule().fill(Buddy.accent))
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Buddy.accentSoft))
    }

    private func row(_ choice: WhisperModelChoice) -> some View {
        let isSelected = picker.selected == choice
        return Button { picker.pick(choice) } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isSelected ? Buddy.accent : Buddy.inkFaint).font(.system(size: 16))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(title(choice)).font(Buddy.text(13, .semibold)).foregroundStyle(Buddy.ink)
                        Text(choice.sizeDescription).font(Buddy.text(11)).foregroundStyle(Buddy.inkFaint)
                        if choice == .defaultChoice { badge(t("Recommended", "Nên dùng"), Buddy.accentInk) }
                        if picker.active == choice, picker.installed.contains(choice) { badge(t("In use", "Đang dùng"), Buddy.mint, strong: true) }
                    }
                    Text(note(choice)).font(Buddy.text(11)).foregroundStyle(Buddy.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                    if picker.downloading == choice {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Buddy.line)
                                Capsule().fill(Buddy.accent).frame(width: geo.size.width * picker.fraction)
                            }
                        }
                        .frame(height: 6)
                        .accessibilityValue("\(Int(picker.fraction * 100))%")
                        Text(t("Downloading \(Int(picker.fraction * 100))% · \(title(picker.active)) keeps working meanwhile",
                               "Đang tải \(Int(picker.fraction * 100))% · \(title(picker.active)) vẫn chạy trong lúc chờ"))
                            .font(Buddy.text(11)).foregroundStyle(Buddy.inkFaint)
                    } else if !picker.installed.contains(choice) {
                        Text(t("Not downloaded · checked with SHA-256 after download", "Chưa tải · kiểm tra SHA-256 sau khi tải"))
                            .font(Buddy.text(11)).foregroundStyle(Buddy.inkFaint)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 12).fill(isSelected ? Buddy.accentSoft.opacity(0.6) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain) // not .disabled while downloading: that greys the progress out; pick() ignores taps then
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("speechModel-\(choice.rawValue)")
    }

    private func badge(_ text: String, _ color: Color, strong: Bool = false) -> some View {
        // strong: white on a solid pill (pale green text on pale green failed contrast)
        Text(text).font(Buddy.text(10, .bold)).foregroundStyle(strong ? Color.white : color)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Capsule().fill(strong ? color : color.opacity(0.15)))
    }

    private func title(_ c: WhisperModelChoice) -> String {
        switch c {
        case .turbo: return "Turbo"
        case .medium: return "Medium"
        case .small: return t("Small (fast)", "Small (nhanh)")
        }
    }

    // Accuracy notes come from scripts/bench_stt.py on an M1 (see docs/SETTINGS_CONTRACT.md).
    private func note(_ c: WhisperModelChoice) -> String {
        switch c {
        case .turbo: return t("Most accurate: about half the Vietnamese mistakes of Medium. A little slower (about 2.4 s per command on an M1).",
                              "Chính xác nhất: lỗi tiếng Việt chỉ bằng khoảng một nửa Medium. Chậm hơn một chút (khoảng 2,4 giây mỗi lệnh trên M1).")
        case .medium: return t("The model BroBuddy used until now. Good English, more Vietnamese mistakes (about 1.7 s per command).",
                               "Mô hình BroBuddy dùng trước đây. Tiếng Anh tốt, tiếng Việt sai nhiều hơn (khoảng 1,7 giây mỗi lệnh).")
        case .small: return t("Smallest and quickest (about 0.5 s). Fine for English, often wrong in Vietnamese.",
                              "Nhỏ và nhanh nhất (khoảng 0,5 giây). Ổn cho tiếng Anh, tiếng Việt hay sai.")
        }
    }
}
#endif
