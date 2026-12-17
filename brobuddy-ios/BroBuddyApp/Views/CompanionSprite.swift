#if os(macOS)
import SwiftUI
import AppKit

@MainActor
final class CompanionModel: ObservableObject {
    @Published var pose: CompanionPose = .normal
    @Published var state: BroBuddyExecutionState = .idle
    @Published var moving = false
    @Published var blocked: Int?
    @Published var recording: Int?
    @Published var pulse = 0
    var clip: String { pose.clip(state: state) }
}

/// Small status badges drawn over the 3D character (the character itself is Companion3DView).
struct CompanionBadges: View {
    @ObservedObject var model: CompanionModel
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var pulse = false
    private let spring = Animation.spring(response: 0.32, dampingFraction: 0.78)

    var body: some View {
        ZStack {
            if model.pose == .shield || model.blocked != nil {
                HStack(spacing: 2) {
                    Image(systemName: "checkmark.shield.fill")
                    if let count = model.blocked { Text(count > 999 ? "999+" : "\(count)") }
                }
                .font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                .padding(.horizontal, 5).padding(.vertical, 4).background(.blue, in: Capsule())
                .scaleEffect(pulse ? 1.18 : 1).offset(x: 30, y: -40)
            }
            if let steps = model.recording {
                Label(String(steps), systemImage: "record.circle.fill")
                    .font(.caption.bold()).padding(4).foregroundStyle(.white)
                    .background(.red, in: Capsule()).offset(y: 50)
            }
        }
        .frame(width: CompanionDisplay.side, height: CompanionDisplay.side)
        .allowsHitTesting(false)
        .task(id: model.pulse) {
            guard model.pulse > 0, !reduced else { return }
            withAnimation(spring) { pulse = true }
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            withAnimation(spring) { pulse = false }
        }
    }
}

/// The window is click-through except over the character's pixels; this view takes every
/// gesture there so the web view never sees a click, drag or context menu.
final class CompanionHost: NSView {
    weak var owner: DesktopCompanion?
    let render: Companion3DView
    private var offset: CGPoint?

    init(model: CompanionModel) {
        let frame = CGRect(x: 0, y: 0, width: CompanionDisplay.side, height: CompanionDisplay.side)
        render = Companion3DView(frame: frame)
        super.init(frame: frame)
        render.autoresizingMask = [.width, .height]
        addSubview(render)
        let badges = NSHostingView(rootView: CompanionBadges(model: model))
        badges.sizingOptions = []
        badges.frame = frame
        badges.autoresizingMask = [.width, .height]
        addSubview(badges)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("BroBuddy")
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
        offset = event.locationInWindow
    }
    override func mouseDragged(with event: NSEvent) {
        guard let offset else { return }
        let mouse = NSEvent.mouseLocation
        owner?.drag(to: CGPoint(x: mouse.x - offset.x, y: mouse.y - offset.y))
    }
    override func mouseUp(with event: NSEvent) {
        offset = nil
        owner?.endDrag()
    }
    override func rightMouseDown(with event: NSEvent) {
        guard let owner else { return }
        let menu = NSMenu()
        menu.addItem(withTitle: Phase4.tr(owner.vi, "Hide for 1 hour", "Ẩn trong 1 giờ"),
                     action: #selector(DesktopCompanion.hideForHour), keyEquivalent: "").target = owner
        menu.addItem(withTitle: Phase4.tr(owner.vi, "Settings…", "Cài đặt…"),
                     action: #selector(DesktopCompanion.openSettings), keyEquivalent: "").target = owner
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}
#endif
