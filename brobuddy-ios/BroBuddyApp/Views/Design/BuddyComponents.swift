#if os(macOS)
import SwiftUI

// Reusable BroBuddy building blocks. Feature screens may use any of these.

extension View {
    /// White porcelain card: soft sky-tinted shadow, hairline edge, big continuous radius.
    func buddySurface(radius: CGFloat = Buddy.radius, fill: Color = Buddy.surface) -> some View {
        background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(fill)
                .shadow(color: Buddy.shadow, radius: 18, y: 8)
        )
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Buddy.line, lineWidth: 1))
    }
}

/// SF Symbol on a soft tinted squircle.
struct BuddyIconBadge: View {
    var icon: String
    var tint: Color = Buddy.accent
    var size: CGFloat = 30
    var filled = false

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(filled ? Color.white : tint)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.34, style: .continuous).fill(filled ? tint : tint.opacity(0.14)))
            .accessibilityHidden(true)
    }
}

/// Sunlit porcelain sky (light) / twilight (dark) backdrop with soft clouds.
struct BuddySkyBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geo in
            let r = max(geo.size.width, geo.size.height)
            ZStack {
                LinearGradient(colors: [Buddy.canvasTop, Buddy.canvasBottom], startPoint: .top, endPoint: .bottom)
                // Soft sunlight / haze as gradients (blurred shapes leave visible edges).
                RadialGradient(colors: [Buddy.accent.opacity(scheme == .dark ? 0.16 : 0.10), .clear],
                               center: UnitPoint(x: 0.85, y: 0.05), startRadius: 0, endRadius: r * 0.55)
                RadialGradient(colors: [Color.white.opacity(scheme == .dark ? 0.03 : 0.7), .clear],
                               center: UnitPoint(x: 0.1, y: 0.95), startRadius: 0, endRadius: r * 0.5)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// Rounded progress bar; `indeterminate` shows a gentle travelling shimmer instead of a lone 0% dot.
struct BuddyProgressBar: View {
    var fraction: Double
    var indeterminate = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Buddy.line)
                if indeterminate {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { tl in
                        let phase = reduceMotion ? 0.35 : tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
                        let w = geo.size.width * 0.32
                        Capsule()
                            .fill(LinearGradient(colors: [Buddy.accent.opacity(0), Buddy.accent, Buddy.accent.opacity(0)],
                                                 startPoint: .leading, endPoint: .trailing))
                            .frame(width: w)
                            .offset(x: -w + (geo.size.width + w) * phase)
                    }
                    .clipShape(Capsule())
                } else {
                    Capsule().fill(Buddy.accentStrong)
                        .frame(width: max(geo.size.height, geo.size.width * min(1, fraction)))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.4), value: fraction)
                }
            }
        }
    }
}

/// Pill button in four flavours.
struct BuddyButton: View {
    enum Style { case primary, secondary, ghost, danger }
    var title: String
    var icon: String? = nil
    var style: Style = .primary
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let icon { Image(systemName: icon).font(.system(size: 13, weight: .bold)) }
                Text(title).font(Buddy.text(13.5, .semibold))
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 36)
            .foregroundStyle(foreground)
            .background(Capsule().fill(background).shadow(color: style == .primary ? Buddy.accent.opacity(0.3) : .clear, radius: 10, y: 4))
            .overlay(Capsule().strokeBorder(style == .secondary ? Buddy.line : .clear, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(BuddyPressStyle())
    }

    private var foreground: Color {
        switch style {
        case .primary: return .white
        case .secondary: return Buddy.ink
        case .ghost: return Buddy.accentInk
        case .danger: return Buddy.coral
        }
    }

    private var background: Color {
        switch style {
        case .primary: return Buddy.accentStrong
        case .secondary: return Buddy.surface
        case .ghost: return .clear
        case .danger: return Buddy.coral.opacity(0.12)
        }
    }
}

/// Springy press feedback shared by Buddy controls.
struct BuddyPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.95 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

/// Small rounded chip: quick actions, filters, tags.
struct BuddyChip: View {
    var title: String
    var icon: String? = nil
    var tint: Color = Buddy.accent
    var selected = false
    var action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon {
                    Image(systemName: icon).font(.system(size: 11.5, weight: .bold)).foregroundStyle(selected ? .white : tint)
                }
                Text(title).font(Buddy.text(12.5, .semibold)).foregroundStyle(selected ? .white : Buddy.ink)
                    .lineLimit(1).fixedSize()
            }
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(Capsule().fill(selected ? tint : (hovering ? Buddy.surface : Buddy.surface.opacity(0.78))))
            .overlay(Capsule().strokeBorder(selected ? .clear : (hovering ? tint.opacity(0.45) : Buddy.line), lineWidth: 1))
            .shadow(color: hovering ? Buddy.shadow : .clear, radius: 8, y: 3)
            .contentShape(Capsule())
        }
        .buttonStyle(BuddyPressStyle())
        .onHover { hovering = $0 }
    }
}

/// Settings-style toggle row with an icon badge.
struct BuddyToggleRow: View {
    var title: String
    var subtitle: String? = nil
    var icon: String = "switch.2"
    var tint: Color = Buddy.accent
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 12) {
            BuddyIconBadge(icon: icon, tint: tint, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Buddy.text(13.5, .semibold)).foregroundStyle(Buddy.ink)
                if let subtitle {
                    Text(subtitle).font(Buddy.text(12)).foregroundStyle(Buddy.inkSoft).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            BuddySwitch(isOn: $isOn).accessibilityLabel(title)
        }
        .padding(.vertical, 4)
    }
}

/// Capsule switch in the brand accent (the stock switch greys out in inactive windows).
struct BuddySwitch: View {
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button { withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) { isOn.toggle() } } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                // Off: a slate track (>= 3:1 against the card) so the state reads without the knob.
                Capsule().fill(isOn ? Buddy.accent : Buddy.adaptive(0x838D9F, 0x6B7387))
                Circle().fill(Color.white).padding(2.5).shadow(color: .black.opacity(0.18), radius: 1.5, y: 1)
            }
            .frame(width: 40, height: 24)
            .opacity(isEnabled ? 1 : 0.5)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

/// Friendly empty state: mascot, title, message and an optional action.
struct BuddyEmptyState: View {
    var pose: BuddyPose = .normal
    var title: String
    var message: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 14) {
            BuddyMascot(pose: pose, size: 132)
            Text(title).font(Buddy.display(20, .bold)).foregroundStyle(Buddy.ink).multilineTextAlignment(.center)
            if let message {
                Text(message).font(Buddy.text(13.5)).foregroundStyle(Buddy.inkSoft)
                    .multilineTextAlignment(.center).frame(maxWidth: 380)
            }
            if let actionTitle, let action {
                BuddyButton(title: actionTitle, icon: "arrow.right", action: action).padding(.top, 4)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Comic speech bubble with a tail toward the speaker.
struct BuddySpeechBubble<Content: View>: View {
    enum Tail { case leading, trailing, bottom, none }
    var tail: Tail = .leading
    var fill: Color = Buddy.surface
    var stroke: Color = Buddy.line
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(BubbleShape(tail: tail).fill(fill).shadow(color: Buddy.shadow, radius: 12, y: 5))
            .overlay(BubbleShape(tail: tail).stroke(stroke, lineWidth: 1))
    }

    struct BubbleShape: Shape {
        var tail: Tail
        func path(in r: CGRect) -> Path {
            let body = Path(roundedRect: r, cornerRadius: 20, style: .continuous)
            var t = Path()
            switch tail {
            case .leading:
                t.move(to: CGPoint(x: r.minX + 18, y: r.maxY))
                t.addQuadCurve(to: CGPoint(x: r.minX - 6, y: r.maxY + 1), control: CGPoint(x: r.minX + 4, y: r.maxY + 1))
                t.addQuadCurve(to: CGPoint(x: r.minX + 1, y: r.maxY - 16), control: CGPoint(x: r.minX + 2, y: r.maxY - 5))
                t.addLine(to: CGPoint(x: r.minX + 18, y: r.maxY - 16))
            case .trailing:
                t.move(to: CGPoint(x: r.maxX - 18, y: r.maxY))
                t.addQuadCurve(to: CGPoint(x: r.maxX + 6, y: r.maxY + 1), control: CGPoint(x: r.maxX - 4, y: r.maxY + 1))
                t.addQuadCurve(to: CGPoint(x: r.maxX - 1, y: r.maxY - 16), control: CGPoint(x: r.maxX - 2, y: r.maxY - 5))
                t.addLine(to: CGPoint(x: r.maxX - 18, y: r.maxY - 16))
            case .bottom:
                t.move(to: CGPoint(x: r.midX - 11, y: r.maxY - 2))
                t.addQuadCurve(to: CGPoint(x: r.midX, y: r.maxY + 10), control: CGPoint(x: r.midX - 3, y: r.maxY + 3))
                t.addQuadCurve(to: CGPoint(x: r.midX + 11, y: r.maxY - 2), control: CGPoint(x: r.midX + 3, y: r.maxY + 3))
            case .none:
                return body
            }
            t.closeSubpath()
            if #available(macOS 14.0, *) { return Path(body.cgPath.union(t.cgPath)) }
            var both = body
            both.addPath(t)
            return both
        }
    }
}

/// Compact status pill: coloured dot + label, optional count badge.
struct BuddyStatusPill: View {
    var label: String
    var tint: Color
    var icon: String? = nil
    var badge: Int = 0
    var pulsing = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 7) {
            ZStack {
                Circle().fill(tint.opacity(0.25)).frame(width: 14, height: 14)
                    .scaleEffect(pulsing && pulse && !reduceMotion ? 1.5 : 1)
                    .opacity(pulsing && pulse && !reduceMotion ? 0 : 1)
                Circle().fill(tint).frame(width: 7, height: 7)
            }
            if let icon { Image(systemName: icon).font(.system(size: 11, weight: .bold)).foregroundStyle(tint) }
            Text(label).font(Buddy.text(12, .semibold)).foregroundStyle(Buddy.ink).lineLimit(1)
            if badge > 0 {
                Text("\(badge)").font(Buddy.mono(10.5, .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 6).frame(height: 17).background(Capsule().fill(Buddy.coral))
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 30)
        .background(Capsule().fill(Buddy.surface.opacity(0.92)).shadow(color: Buddy.shadow, radius: 8, y: 3))
        .overlay(Capsule().strokeBorder(Buddy.line, lineWidth: 1))
        .onAppear {
            guard pulsing, !reduceMotion else { return }
            withAnimation(.easeOut(duration: 1.3).repeatForever(autoreverses: false)) { pulse = true }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Page title row used by every shell destination.
struct BuddyPageHeader<Trailing: View>: View {
    var title: String
    var subtitle: String? = nil
    var pose: BuddyPose? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            if let pose {
                BuddyMascot(pose: pose, size: 52, animated: false, portrait: true)
                    .background(Circle().fill(Buddy.accentSoft))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Buddy.display(26)).foregroundStyle(Buddy.ink)
                if let subtitle {
                    Text(subtitle).font(Buddy.text(13)).foregroundStyle(Buddy.inkSoft).lineLimit(2)
                }
            }
            Spacer(minLength: 12)
            trailing()
        }
    }
}

extension BuddyPageHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, pose: BuddyPose? = nil) {
        self.init(title: title, subtitle: subtitle, pose: pose) { EmptyView() }
    }
}

/// Mono uppercase micro label (website section labels).
struct BuddyEyebrow: View {
    var text: String
    var body: some View {
        // A monospaced space is a full letter cell plus tracking, so "RECENT CHATS" read as a double gap;
        // a tiny proportional space keeps words together like the website's eyebrows.
        let words = text.uppercased().split(separator: " ").map(String.init)
        words.dropFirst().reduce(Text(words.first ?? "")) { $0 + Text(" ").font(Buddy.text(5)) + Text($1) }
            .font(Buddy.mono(10.5, .semibold))
            .tracking(1.4)
            .foregroundStyle(Buddy.inkFaint)
    }
}
#endif
