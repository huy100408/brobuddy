#if os(macOS)
import SwiftUI

struct FeatureContext {
    let settings: ServerConnectionSettings
    let vi: Bool
    var api: BroBuddyAPIClient { LocalServerRedirectBlocker.client }
    func t(_ en: String, _ vn: String) -> String { Phase4.tr(vi, en, vn) }
    func message(_ error: Error) -> String { Phase4.message(error, vi: vi) }
    var locale: Locale { Locale(identifier: vi ? "vi_VN" : "en_US") }
    var reload: String { t("Refresh", "Làm mới") }
    var cancel: String { t("Cancel", "Hủy") }
    var loading: String { t("Just a moment…", "Chờ chút nhé…") }
}

/// ImageRenderer can't draw AppKit scroll views. For a still image, lay out
/// the same content at its natural height and clip it to the viewport instead.
private struct FeatureNarrow: EnvironmentKey { static let defaultValue = false }
private struct FeatureStill: EnvironmentKey { static let defaultValue = false }
private struct FeatureNow: EnvironmentKey { static let defaultValue: Date? = nil }
extension EnvironmentValues {
    /// A fixed clock for stills; nil means the real time.
    var featureNow: Date? {
        get { self[FeatureNow.self] }
        set { self[FeatureNow.self] = newValue }
    }
    var featureNarrow: Bool {
        get { self[FeatureNarrow.self] }
        set { self[FeatureNarrow.self] = newValue }
    }
    var featureStill: Bool {
        get { self[FeatureStill.self] }
        set { self[FeatureStill.self] = newValue }
    }
}

/// Switch columns at the content width rather than the window width.
struct FeaturePage<Content: View>: View {
    @Environment(\.featureStill) private var still
    @ViewBuilder var content: (_ compact: Bool) -> Content
    var body: some View {
        GeometryReader { proxy in
            let narrow = proxy.size.width < 740
            let page = VStack(alignment: .leading, spacing: 18) {
                    content(narrow)
                }
                .environment(\.featureNarrow, narrow)
                .frame(maxWidth: 1040, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, proxy.size.width < 600 ? 18 : 34)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity)
            if still {
                page.frame(width: proxy.size.width, height: proxy.size.height, alignment: .top).clipped()
            } else { ScrollView { page.frame(minHeight: proxy.size.height, alignment: .top) } }
        }
        .foregroundStyle(Buddy.ink)
        .font(Buddy.text(14, .medium))
        .tint(Buddy.accent)
        .background(LinearGradient(colors: [Buddy.canvasTop, Buddy.canvasBottom, Buddy.canvasBottom],
                                   startPoint: .top, endPoint: .bottom))
    }
}

struct FeatureTitle: View {
    let eyebrow: String
    let title: String
    var detail: String? = nil
    @Environment(\.featureNarrow) private var narrow
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(eyebrow.uppercased()).tracking(1.5).font(Buddy.mono(11, .bold)).foregroundStyle(Buddy.accentInk)
            Text(title).font(Buddy.display(narrow ? 30 : 36)).tracking(-0.8).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let detail { Text(detail).featureNote().frame(maxWidth: 560, alignment: .leading) }
        }
    }
}

extension View {
    func featureNote() -> some View {
        font(Buddy.text(13, .medium)).foregroundStyle(Buddy.inkSoft).lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct FeatureActionStyle: ButtonStyle {
    var primary = false
    var height: CGFloat = 40
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(Buddy.text(14, .bold)).lineLimit(1).fixedSize()
            .padding(.horizontal, 16).frame(height: height)
            .foregroundStyle(primary ? Color.white : Buddy.ink)
            .background(Capsule().fill(primary ? Buddy.accent : Buddy.surface))
            .overlay(Capsule().strokeBorder(primary ? Color.clear : Buddy.line))
            .shadow(color: primary ? Buddy.accent.opacity(0.20) : .clear, radius: 7, y: 4)
            .opacity(!enabled ? 0.54 : configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
    }
}

struct FeatureReload: View {
    let context: FeatureContext
    let action: () -> Void
    var body: some View {
        Button(action: action) { Image(systemName: "arrow.clockwise").frame(width: 10) }
            .buttonStyle(FeatureActionStyle()).help(context.reload).accessibilityLabel(context.reload)
            .keyboardShortcut("r", modifiers: .command)
    }
}

struct FeatureField: View {
    let hint: String
    let icon: String
    @Binding var text: String
    var big = false
    var height: CGFloat? = nil
    var submit: () -> Void = {}
    @Environment(\.featureStill) private var still
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(Buddy.accentInk).accessibilityHidden(true)
            ZStack(alignment: .leading) {
                if text.isEmpty {
                    // Placeholder reads lighter than typed text (still >= 4.5:1).
                    Text(hint).foregroundStyle(Buddy.inkFaint.opacity(0.85)).lineLimit(1).allowsHitTesting(false).accessibilityHidden(true)
                }
                if still { Text(verbatim: text) }
                else {
                    TextField("", text: $text).textFieldStyle(.plain).onSubmit(submit).focused($focused)
                        .accessibilityLabel(hint).autocorrectionDisabled()
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(Buddy.text(big ? 20 : 14, big ? .bold : .medium))
        .padding(.horizontal, 16).frame(height: height ?? (big ? 58 : 44))
        .background(Buddy.surface, in: RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(!still && focused ? Buddy.accent : Buddy.line, lineWidth: 1.5))
        .contentShape(Rectangle()).onTapGesture { focused = true }
    }
}

struct FeatureNotice: View {
    let message: String
    var pose: BuddyPose = .coffee
    var body: some View {
        HStack(spacing: 14) {
            BuddyMascot(pose: pose, size: 54, animated: false).accessibilityHidden(true)
            Text(verbatim: message).featureNote()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct FeatureTag: View {
    let icon: String
    let label: String
    var tint: Color = Buddy.accentInk
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon).foregroundStyle(tint).accessibilityHidden(true)
            Text(verbatim: label).font(Buddy.text(12, .bold)).lineLimit(1)
        }
        .padding(.horizontal, 11).padding(.vertical, 6).background(Buddy.surface, in: Capsule())
    }
}

struct FeatureSwitch: ToggleStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 8) {
                configuration.label
                Spacer(minLength: 2)
                Capsule().fill(configuration.isOn ? Buddy.accent : Buddy.inkFaint)
                    .frame(width: 38, height: 23)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(.white).padding(3).shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                    }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).opacity(enabled ? 1 : 0.56)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}
#endif
