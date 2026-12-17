#if os(macOS)
import SwiftUI

struct FindItScreen: View {
    let c: FeatureContext
    let find: FindTracker
    let recent: [FeatureActivity]
    let connected: Bool
    let ready: Bool
    let canDraw: Bool
    let enable: () -> Void
    let ask: (String) -> Void
    @State private var question = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.featureNow) private var clock

    private var query: String { question.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var available: Bool { connected && ready && !find.active && canDraw }
    private var examples: [String] {
        c.vi ? ["Nút Xuất ở đâu?", "Bật chế độ tối ở đâu?", "Đổi cỡ chữ ở đâu?"]
             : ["Where’s Export?", "Where’s Dark Mode?", "How do I change the font size?"]
    }
    private var pose: BuddyPose {
        switch find.phase {
        case .idle: return question.isEmpty ? .normal : .typing
        case .looking: return .working
        case .found, .circled: return .success
        case .missed: return .sad
        }
    }

    var body: some View {
        FeaturePage { compact in
            HStack {
                FeatureTitle(eyebrow: c.t("Find it  /  Screen guide", "Tìm giúp  /  Chỉ trên màn hình"),
                             title: c.t("Where’s that\nbutton?", "Nút đó\nở đâu nhỉ?"),
                             detail: c.t("Keep the other app in view so BroBuddy can circle the control.",
                                         "Cứ để ứng dụng hiện trên màn hình. BroBuddy sẽ tìm và khoanh tròn giúp bạn."))
                Spacer(minLength: 4)
                guide(compact: compact)
            }
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    FeatureField(hint: c.t("What should I point to?", "Bạn muốn tìm gì?"), icon: "scope",
                                 text: $question, big: !compact, submit: send)
                    Button(action: send) {
                        Label(c.t("Find it", "Tìm giúp"), systemImage: "arrow.up.right")
                    }
                    .buttonStyle(FeatureActionStyle(primary: true, height: compact ? 40 : 58)).disabled(!available || query.isEmpty)
                }
                ViewThatFits(in: .horizontal) {
                    HStack { suggestions }.fixedSize()
                    VStack(alignment: .leading, spacing: 6) { suggestions }
                }
            }
            BuddyCard {
                if !connected {
                    FeatureNotice(message: c.t("Connect to the BroBuddy server to ask about your screen.",
                                               "Hãy kết nối với máy chủ BroBuddy để hỏi về màn hình."), pose: .sad)
                } else if !canDraw {
                    HStack {
                        FeatureNotice(message: c.t("Show the desktop buddy so it can draw on your screen.",
                                                   "Bật BroBuddy trên màn hình để khoanh tròn mục cần tìm."))
                        Button(c.t("Show buddy", "Hiện BroBuddy"), action: enable).buttonStyle(FeatureActionStyle())
                    }
                } else if find.phase == .missed {
                    FeatureNotice(message: c.t("No mark appeared. Check the reply in chat or put the control in view and try again.",
                                               "Chưa thấy dấu nào. Xem câu trả lời trong chat hoặc đưa mục cần tìm ra màn hình rồi thử lại."), pose: .sad)
                } else {
                    if !find.question.isEmpty { Text(verbatim: find.question).font(Buddy.display(17)).lineLimit(2) }
                    HStack(spacing: compact ? 6 : 12) {
                        stage(1, c.t("Looking", "Đang tìm"), "magnifyingglass")
                        connector(2)
                        stage(2, c.t("Found", "Đã thấy"), "scope")
                        connector(3)
                        stage(3, c.t("Circled", "Đã khoanh"), "pencil.and.outline")
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: progress)
                    if !ready && !find.active {
                        Text(c.t("Wait for the current task to finish first.", "Chờ tác vụ hiện tại xong rồi thử nhé.")).featureNote()
                    }
                }
                Label(c.t("This sends a chat message and asks to see your screen. BroBuddy never clicks without asking.",
                          "Câu hỏi được gửi vào chat để BroBuddy xem màn hình. BroBuddy luôn hỏi bạn trước khi bấm."),
                      systemImage: "hand.raised.fill").featureNote()
            }
            FeaturePanel(title: c.t("Recent finds", "Vừa tìm"), icon: "clock.arrow.circlepath", spacing: 6) {
                if recent.isEmpty {
                    FeatureNotice(message: c.t("Pick an example above, then press Return. Your questions will appear here.",
                                               "Chọn một ví dụ ở trên rồi nhấn Return. Câu hỏi của bạn sẽ hiện ở đây."))
                }
                let rows = Array(recent.prefix(6))
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                    Button { question = item.title } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "clock.arrow.circlepath").foregroundStyle(Buddy.accentInk)
                            Text(verbatim: item.title).lineLimit(1)
                            Spacer()
                            Text(FeatureTime.relative(item.date.timeIntervalSince1970, vi: c.vi, now: clock ?? Date())).featureNote()
                            Image(systemName: "arrow.up.left").foregroundStyle(Buddy.inkSoft)
                        }
                        .padding(.vertical, 9).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel(c.t("Ask again: ", "Hỏi lại: ") + item.title)
                    if index + 1 < rows.count { Divider() }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var progress: Int {
        switch find.phase {
        case .idle, .missed: return 0
        case .looking: return 1
        case .found: return 2
        case .circled: return 3
        }
    }

    private var suggestions: some View {
        ForEach(examples, id: \.self) { example in
            Button { question = example } label: {
                Text(example).font(Buddy.text(13, .semibold)).padding(.vertical, 8).padding(.horizontal, 13)
                    .background(Buddy.surface.opacity(0.86), in: Capsule())
                    .overlay(Capsule().strokeBorder(Buddy.line))
            }.buttonStyle(.plain)
        }
    }

    private func send() {
        guard available, !query.isEmpty else { return }
        ask(query)
        question = ""
    }

    private func connector(_ index: Int) -> some View {
        Capsule().fill(progress >= index ? Buddy.accent : Buddy.line).frame(height: 3)
    }

    /// Circled is the last stage, so reaching it is "done" like every earlier stage.
    private func done(_ index: Int) -> Bool { progress > index || (index == 3 && progress == 3) }

    private func stage(_ index: Int, _ title: String, _ icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: done(index) ? "checkmark" : icon)
                .foregroundStyle(progress >= index ? Color.white : Buddy.inkSoft)
                .frame(width: 32, height: 32).background(progress >= index ? Buddy.accent : Buddy.surfaceSoft, in: Circle())
            Text(title).font(Buddy.text(14, .bold)).foregroundStyle(progress >= index ? Buddy.accentInk : Buddy.inkSoft)
        }
        .accessibilityElement(children: .combine).accessibilityLabel(title)
        .accessibilityAddTraits(progress == index ? .isSelected : [])
    }

    private func guide(compact: Bool) -> some View {
        ZStack {
            if !compact {
                Label(c.t("Export", "Xuất"), systemImage: "square.and.arrow.up")
                    .font(Buddy.display(16, .bold)).padding(.horizontal, 18).padding(.vertical, 10)
                    .background(Buddy.surface, in: RoundedRectangle(cornerRadius: 12))
                    .overlay { Ellipse().stroke(Buddy.accent, lineWidth: 3.5).padding(-10).rotationEffect(.degrees(-6)) }
                    .rotationEffect(.degrees(-5)).offset(x: -94, y: 23)
            }
            BuddyMascot(pose: pose, size: compact ? 114 : 174, animated: false)
                .overlay(alignment: .bottomLeading) {
                    Image(systemName: "pencil").font(.system(size: compact ? 34 : 55, weight: .bold))
                        .foregroundStyle(Buddy.accentInk).shadow(color: Buddy.shadow, radius: 3, y: 3)
                        .rotationEffect(.degrees(7)).offset(x: compact ? -8 : -14, y: compact ? -24 : -40)
                }
                .offset(x: compact ? 0 : 79)
        }
        .frame(width: compact ? 114 : 350, height: compact ? 120 : 184).accessibilityHidden(true)
    }
}
#endif
