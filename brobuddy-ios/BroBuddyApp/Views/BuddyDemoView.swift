#if os(macOS)
import AppKit
import SwiftUI

/// Try before setup: a 60-second, fully offline taste of BroBuddy. No permissions, no AI, no
/// server: the walkthrough runs on a pretend window and the instant commands are canned.
enum DemoStage: Int, CaseIterable { case hello, walkthrough, instant, ready }

struct DemoCommand: Equatable {
    let id: String
    let icon: String
    let en: (ask: String, reply: String)
    let vi: (ask: String, reply: String)
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }

    static let all = [
        DemoCommand(id: "timer", icon: "timer", en: ("Set a 5 minute timer", "Timer set for 5:00. I'll ping you."),
                    vi: ("Hẹn giờ 5 phút", "Đã hẹn 5:00. Hết giờ BroBuddy báo nhé.")),
        DemoCommand(id: "volume", icon: "speaker.wave.2.fill", en: ("Volume to 30%", "Volume is now 30%."),
                    vi: ("Âm lượng 30%", "Âm lượng giờ là 30%.")),
        DemoCommand(id: "dark", icon: "moon.fill", en: ("Turn on dark mode", "Dark mode is on. Easy on the eyes!"),
                    vi: ("Bật chế độ tối", "Đã bật chế độ tối. Dịu mắt hơn rồi!")),
    ]
}

/// Pure demo state, so the flow is testable without a window.
struct BuddyDemoState: Equatable {
    var stage: DemoStage = .hello
    var clickedTarget = false
    var missedClicks = 0
    var ran: DemoCommand?

    var canAdvance: Bool {
        switch stage {
        case .walkthrough: return clickedTarget
        case .instant: return ran != nil
        default: return true
        }
    }

    mutating func advance() {
        guard let next = DemoStage(rawValue: stage.rawValue + 1) else { return }
        stage = next
    }

    /// A click on the pretend window. Only the ringed button finishes the step.
    mutating func click(isTarget: Bool) {
        guard stage == .walkthrough, !clickedTarget else { return }
        if isTarget { clickedTarget = true } else { missedClicks += 1 }
    }

    mutating func run(_ command: DemoCommand) {
        guard stage == .instant else { return }
        ran = command
    }
}

struct BuddyDemoView: View {
    let vi: Bool
    /// Snapshots: a fixed state and a still mascot instead of WebGL.
    var frozen: DemoStage? = nil
    var seed = BuddyDemoState()
    var onFinish: () -> Void

    @State private var demo = BuddyDemoState()
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func t(_ en: String, _ vn: String) -> String { Phase4.tr(vi, en, vn) }
    private var motion: Animation { reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.4, dampingFraction: 0.82) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                BuddyLogo(size: 26)
                Text(t("Meet BroBuddy", "Làm quen BroBuddy")).font(Buddy.display(17)).foregroundStyle(Buddy.ink)
                Text(t("60-second demo · no permissions needed", "Thử 60 giây · không cần cấp quyền"))
                    .font(Buddy.text(11.5, .semibold)).foregroundStyle(Buddy.accentInk)
                    .padding(.horizontal, 9).frame(height: 22).background(Capsule().fill(Buddy.accentSoft))
                Spacer()
                Text(t("Step \(demo.stage.rawValue + 1)/\(DemoStage.allCases.count)", "Bước \(demo.stage.rawValue + 1)/\(DemoStage.allCases.count)"))
                    .font(Buddy.text(11.5, .semibold)).foregroundStyle(Buddy.inkSoft).accessibilityHidden(true)
                HStack(spacing: 6) {
                    ForEach(DemoStage.allCases, id: \.self) { s in
                        Capsule().fill(s.rawValue <= demo.stage.rawValue ? Buddy.accent : Buddy.inkFaint.opacity(0.35))
                            .frame(width: s == demo.stage ? 22 : 8, height: 8)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(t("Demo step \(demo.stage.rawValue + 1) of \(DemoStage.allCases.count)",
                                      "Bước thử \(demo.stage.rawValue + 1)/\(DemoStage.allCases.count)"))
                if demo.stage != .ready {
                    Button(t("Skip demo", "Bỏ qua")) { onFinish() }
                        .buttonStyle(.plain).font(Buddy.text(12.5, .semibold)).foregroundStyle(Buddy.inkSoft).padding(.leading, 8)
                }
            }
            .padding(.horizontal, 28).padding(.top, 20)
            Group {
                switch demo.stage {
                case .hello: hello
                case .walkthrough: walkthrough
                case .instant: instant
                case .ready: ready
                }
            }
            .id(demo.stage)
            .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 28)
            HStack {
                Text(hint).font(Buddy.text(12.5)).foregroundStyle(Buddy.inkSoft)
                Spacer()
                if demo.stage != .ready {
                    // Before the click this button does the step for you; the ring is the real action.
                    Button(demo.canAdvance ? t("Next", "Tiếp") : t("Show me", "Cho xem")) { next() }
                        .buttonStyle(BuddySoftButtonStyle(prominent: demo.canAdvance))
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 28).padding(.bottom, 20)
        }
        .background(BuddySkyBackground())
        .foregroundStyle(Buddy.ink)
        .onAppear {
            demo = seed
            if let frozen { demo.stage = frozen; return }
            if !reduceMotion { withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true } }
        }
        .task(id: demo.stage) {
            // Hello plays by itself, then the demo moves on; later steps wait for the user.
            guard frozen == nil, demo.stage == .hello else { return }
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if demo.stage == .hello { withAnimation(motion) { demo.advance() } }
        }
    }

    private var hint: String {
        switch demo.stage {
        case .hello: return t("Watch for a moment, or press Next.", "Xem một chút, hoặc bấm Tiếp.")
        case .walkthrough: return demo.clickedTarget ? t("That's a walkthrough: I point, you click.", "Đó là hướng dẫn: BroBuddy chỉ, bạn bấm.")
                                                     : t("Click the button inside the blue ring. Stuck? “Show me” does it for you.",
                                                         "Bấm nút trong vòng xanh nhé. Bí quá? “Cho xem” sẽ làm giúp bạn.")
        case .instant: return t("Simple asks run instantly, without any AI.", "Việc đơn giản chạy ngay, không cần AI.")
        case .ready: return t("Setup takes about 2 minutes. Stop and come back any time.", "Thiết lập mất khoảng 2 phút. Dừng giữa chừng rồi quay lại cũng được.")
        }
    }

    private func next() {
        withAnimation(motion) {
            switch demo.stage {
            case .walkthrough where !demo.clickedTarget: demo.click(isTarget: true)
            case .instant where demo.ran == nil: demo.run(DemoCommand.all[0])
            default: demo.advance()
            }
        }
    }

    // MARK: Stages

    private var hello: some View {
        HStack(spacing: 18) {
            Group {
                if frozen != nil { BuddyMascot(pose: .success, size: 250, animated: false) }
                else { Buddy3DWave().frame(width: 260, height: 260) }
            }
            BuddySpeechBubble(tail: .leading) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(t("Hi! I'm BroBuddy 👋", "Chào! BroBuddy đây 👋"))
                        .font(Buddy.display(28)).foregroundStyle(Buddy.ink)
                    Text(t("I show you where to click, do small jobs instantly, and help with homework, files and apps. No setup needed. Let me show you!",
                           "BroBuddy chỉ cho bạn chỗ cần bấm, làm việc nhỏ ngay lập tức, và giúp bài tập, tệp, ứng dụng. Chưa cần thiết lập gì. Xem thử nhé!"))
                        .font(Buddy.text(14)).foregroundStyle(Buddy.inkSoft).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 18).padding(.vertical, 14)
            }
            .frame(maxWidth: 420)
        }
    }

    private var walkthrough: some View {
        HStack(alignment: .center, spacing: 40) {
            DemoFakeWindow(vi: vi, done: demo.clickedTarget, pulse: pulse) { isTarget in
                withAnimation(motion) { demo.click(isTarget: isTarget) }
            }
            .frame(width: 600, height: 380)
            // Card centred on the window, like a real walkthrough card beside the app.
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    BuddyMascot(pose: demo.clickedTarget ? .success : .normal, size: 46, animated: false, portrait: true)
                    Text(demo.clickedTarget ? t("Nice click!", "Bấm chuẩn!") : t("Pretend walkthrough", "Hướng dẫn làm thử"))
                        .font(Buddy.text(12, .bold)).foregroundStyle(demo.clickedTarget ? Buddy.mint : Buddy.accentInk)
                }
                Text(demo.clickedTarget ? t("You found Share! In real apps I find buttons like this for you, step by step.",
                                            "Bạn tìm ra Chia sẻ rồi! Trong ứng dụng thật, BroBuddy tìm nút giúp bạn, từng bước một.")
                                        : t("To send this photo to Grandma, click “Share” at the top right of the Photos window.",
                                            "Để gửi ảnh này cho bà, bấm “Chia\u{00A0}sẻ” ở góc trên bên phải cửa sổ Ảnh."))
                    .font(Buddy.text(14, .semibold)).foregroundStyle(Buddy.ink).fixedSize(horizontal: false, vertical: true)
                if !demo.clickedTarget {
                    Label(demo.missedClicks > 0 ? t("Almost! Look for the blue ring.", "Gần đúng rồi! Tìm vòng xanh nhé.") : t("Your turn!", "Tới lượt bạn!"),
                          systemImage: "cursorarrow.click.2")
                        .font(Buddy.text(12, .bold)).foregroundStyle(Buddy.accentInk)
                        .padding(.horizontal, 10).frame(height: 24).background(Capsule().fill(Buddy.accentSoft))
                }
            }
            .padding(16).frame(width: 280, alignment: .leading)
            .buddySurface(radius: 18)
        }
    }

    private var instant: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "bolt.fill").foregroundStyle(Buddy.sun)
                Text(demo.ran.map { vi ? $0.vi.ask : $0.en.ask } ?? t("Tap something to ask…", "Chọn một câu để hỏi…"))
                    .font(Buddy.text(15, .semibold)).foregroundStyle(demo.ran == nil ? Buddy.inkFaint : Buddy.ink)
                Spacer()
                Image(systemName: "mic.fill").foregroundStyle(Buddy.accent)
            }
            .padding(.horizontal, 16).frame(height: 48).frame(maxWidth: .infinity)
            .buddySurface(radius: 24)
            HStack(spacing: 8) {
                ForEach(DemoCommand.all, id: \.id) { c in
                    BuddyChip(title: vi ? c.vi.ask : c.en.ask, icon: c.icon, selected: demo.ran == c) {
                        withAnimation(motion) { demo.run(c) }
                    }
                }
            }
            if let ran = demo.ran {
                HStack(spacing: 12) {
                    BuddyMascot(pose: .success, size: 56, animated: false, portrait: true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(vi ? ran.vi.reply : ran.en.reply).font(Buddy.text(14, .bold)).foregroundStyle(Buddy.ink)
                        Text(t("Done in 0.1 s · no AI needed · (pretend, nothing changed)",
                               "Xong trong 0,1 giây · không cần AI · (làm thử, không đổi gì)"))
                            .font(Buddy.text(11.5)).foregroundStyle(Buddy.inkSoft)
                    }
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .buddySurface(radius: 18)
                .transition(.scale(scale: 0.95).combined(with: .opacity))
            }
        }
        .frame(width: 600, alignment: .leading)
    }

    private var ready: some View {
        VStack(spacing: 16) {
            BuddyMascot(pose: .coffee, size: 170, animated: frozen == nil)
            Text(t("That's me! Now let's set you up.", "Đó là BroBuddy! Giờ cùng thiết lập nhé."))
                .font(Buddy.display(26)).foregroundStyle(Buddy.ink)
            Text(t("Pick a language, a name and an AI. Every permission is optional.",
                   "Chọn ngôn ngữ, tên và AI. Quyền nào cũng tùy bạn."))
                .font(Buddy.text(14)).foregroundStyle(Buddy.inkSoft)
            Button(t("Set up BroBuddy", "Thiết lập BroBuddy")) { onFinish() }
                .buttonStyle(BuddySoftButtonStyle(prominent: true))
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
    }
}

/// The pretend app window for the demo walkthrough: only "Share" is the target.
struct DemoFakeWindow: View {
    let vi: Bool
    let done: Bool
    var pulse = false
    var onClick: (Bool) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0.opacity(0.85)).frame(width: 11, height: 11) }
                Text(vi ? "Ảnh · Chuyến đi biển" : "Photos · Beach trip").font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.black.opacity(0.7)).padding(.leading, 10)
                Spacer()
                button(vi ? "Sửa" : "Edit", target: false)
                button(vi ? "Xóa" : "Delete", target: false)
                    .padding(.trailing, 10)
                button(vi ? "Chia sẻ" : "Share", target: true)
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(done ? Buddy.mint : Buddy.accent, lineWidth: 3)
                            .frame(width: 86, height: 38)
                            .scaleEffect(done ? 1 : (pulse ? 1.06 : 0.97))
                            .shadow(color: (done ? Buddy.mint : Buddy.accent).opacity(0.5), radius: 6)
                            .allowsHitTesting(false)
                    )
            }
            // Extra room on the right and a taller bar so the ring never touches the window edge.
            .padding(.leading, 14).padding(.trailing, 28).frame(height: 60).background(Color(white: 0.95))
            ZStack {
                Buddy.mist
                HStack(spacing: 16) {
                    ForEach(0..<3) { i in
                        DemoPhotoTile(index: i)
                            .onTapGesture { onClick(false) }
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: .black.opacity(0.22), radius: 18, y: 8)
        .environment(\.colorScheme, .light)
    }

    private func button(_ title: String, target: Bool) -> some View {
        Button { onClick(target) } label: {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(target ? .white : .black.opacity(0.75))
                .frame(width: 70, height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(target ? Color.blue : Color.black.opacity(0.06)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

/// Little illustrated beach photos in the brand palette (sky, mist, accent, sun): sunny sea,
/// BroBuddy at the beach, and a sandcastle. Shapes only, no stock gradients.
struct DemoPhotoTile: View {
    let index: Int
    private let sea = Color(red: 0x1F / 255, green: 0x85 / 255, blue: 0xFF / 255)
    private let sand = Color(red: 0xFF / 255, green: 0xE3 / 255, blue: 0xA8 / 255)
    private let sun = Color(red: 0xFF / 255, green: 0xC8 / 255, blue: 0x57 / 255)

    var body: some View {
        ZStack(alignment: .bottom) {
            Buddy.sky
            switch index {
            case 0:
                Circle().fill(sun).frame(width: 54, height: 54).offset(x: 34, y: -140)
                wave(sea.opacity(0.55), height: 92)
                wave(sea, height: 60)
                Image(systemName: "sailboat.fill").font(.system(size: 26)).foregroundStyle(.white).offset(x: -30, y: -70)
            case 1:
                // BroBuddy's own beach selfie: the full-body still standing on the sand.
                wave(sea.opacity(0.45), height: 120)
                sandBand
                if let art = BuddyArt.image("buddy-success-hero") {
                    Image(nsImage: art).resizable().interpolation(.high).scaledToFit().frame(width: 150).offset(y: -18)
                }
            default:
                Circle().fill(sun.opacity(0.9)).frame(width: 34, height: 34).offset(x: -44, y: -150)
                sandBand
                castle.offset(y: -36)
                // flag.fill draws its own pole; it stands on the middle tower.
                Image(systemName: "flag.fill").font(.system(size: 20)).foregroundStyle(Color(red: 0.9, green: 0.28, blue: 0.3)).offset(x: 8, y: -97)
            }
        }
        // Size before clipping: the wide wave ellipses must not widen the tile.
        .frame(width: 160, height: 220)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white, lineWidth: 3))
        .shadow(color: sea.opacity(0.15), radius: 6, y: 3)
        .accessibilityHidden(true)
    }

    private var sandBand: some View { Rectangle().fill(sand).frame(height: 70) }

    private func wave(_ color: Color, height: CGFloat) -> some View {
        // A wide ellipse whose top shows above the tile's bottom edge reads as a soft wave.
        Ellipse().fill(color).frame(width: 260, height: height * 2).offset(y: height)
    }

    private var castle: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) { ForEach(0..<3) { _ in Rectangle().fill(sand.opacity(0.9)).frame(width: 12, height: 12) } }
            Rectangle().fill(Color(red: 0xF2 / 255, green: 0xC9 / 255, blue: 0x7D / 255)).frame(width: 60, height: 50)
                .overlay(Capsule().fill(Color(red: 0.55, green: 0.38, blue: 0.2).opacity(0.5)).frame(width: 14, height: 22), alignment: .bottom)
        }
    }
}

/// The real 3D BroBuddy celebrating and waving (arm up, down) in the demo. Offline three.js page.
struct Buddy3DWave: NSViewRepresentable {
    func makeNSView(context: Context) -> Companion3DView {
        let view = Companion3DView(frame: .zero)
        view.play(CompanionPose.success.clip())
        context.coordinator.start(view)
        return view
    }

    func updateNSView(_ nsView: Companion3DView, context: Context) {}

    static func dismantleNSView(_ nsView: Companion3DView, coordinator: Coordinator) {
        coordinator.timer?.invalidate()
        nsView.tearDown()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var timer: Timer?
        private var up = false
        func start(_ view: Companion3DView) {
            timer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: true) { [weak view, weak self] _ in
                guard let self else { return }
                self.up.toggle()
                MainActor.assumeIsolated { view?.point(self.up ? 1 : 0) }
            }
        }
    }
}
#endif
