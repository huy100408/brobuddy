import SwiftUI

/// Item definition for `AppleSegmentedControl`.
public struct AppleSegmentedItem<Value: Hashable>: Identifiable {
    public let value: Value
    public let title: String
    public let icon: String?

    public var id: Value { value }

    public init(_ value: Value, title: String, icon: String? = nil) {
        self.value = value
        self.title = title
        self.icon = icon
    }
}

/// An Apple Human Interface Guidelines segmented control featuring a recessed frosted track,
/// fluid sliding selection pill via `matchedGeometryEffect`, crisp typography, and dynamic dividers.
public struct AppleSegmentedControl<Value: Hashable>: View {
    @Binding var selection: Value
    let items: [AppleSegmentedItem<Value>]
    var controlHeight: CGFloat
    var horizontalPadding: CGFloat
    var fullWidth: Bool

    @Namespace private var animationNamespace
    @State private var hoveredValue: Value? = nil
    @Environment(\.colorScheme) private var colorScheme

    public init(
        selection: Binding<Value>,
        items: [AppleSegmentedItem<Value>],
        controlHeight: CGFloat = 30,
        horizontalPadding: CGFloat = 12,
        fullWidth: Bool = true
    ) {
        self._selection = selection
        self.items = items
        self.controlHeight = controlHeight
        self.horizontalPadding = horizontalPadding
        self.fullWidth = fullWidth
    }

    // Split out of `body`: older Swift compilers (CI) time out type-checking the inline ternaries.
    private func labelColor(selected: Bool, hovered: Bool) -> Color {
        #if os(macOS)
        if selected { return .white }
        return hovered ? Buddy.ink : Buddy.inkSoft
        #else
        let dark = colorScheme == .dark
        if selected { return dark ? .white : .black }
        if hovered { return dark ? Color.white.opacity(0.95) : Color.black.opacity(0.9) }
        return dark ? Color.white.opacity(0.68) : Color.black.opacity(0.6)
        #endif
    }

    @ViewBuilder
    private var selectedPill: some View {
        #if os(macOS)
        // BroBuddy desktop: accent capsule on a porcelain track.
        Capsule(style: .continuous)
            .fill(Buddy.accentStrong)
            .shadow(color: Buddy.accent.opacity(0.25), radius: 4, y: 2)
            .matchedGeometryEffect(id: "activeSegmentPill", in: animationNamespace)
        #else
        let dark = colorScheme == .dark
        let colors: [Color] = dark ? [Color.white.opacity(0.24), Color.white.opacity(0.16)] : [Color.white, Color(white: 0.98)]
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return shape
            .fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
            .overlay(shape.strokeBorder(dark ? Color.white.opacity(0.20) : Color.black.opacity(0.08), lineWidth: 0.5))
            .shadow(color: Color.black.opacity(dark ? 0.35 : 0.12), radius: 3, x: 0, y: 1.5)
            .matchedGeometryEffect(id: "activeSegmentPill", in: animationNamespace)
        #endif
    }

    public var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                let isSelected = (selection == item.value)
                let isHovered = (hoveredValue == item.value)

                // Dynamic Apple separator between adjacent unselected items
                if index > 0 {
                    let prevIsSelected = (selection == items[index - 1].value)
                    let showDivider = !isSelected && !prevIsSelected
                    Rectangle()
                        .fill(colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.12))
                        .frame(width: 1, height: max(10, controlHeight - 16))
                        .opacity(showDivider && !Self.capsuleLook ? 1.0 : 0.0)
                }

                Button {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                        selection = item.value
                    }
                } label: {
                    HStack(spacing: 6) {
                        if let icon = item.icon {
                            Image(systemName: icon)
                                .font(.system(size: max(11, controlHeight * 0.4), weight: isSelected ? .semibold : .medium))
                        }
                        Text(item.title)
                            .font(.system(size: max(12, controlHeight * 0.41), weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundColor(labelColor(selected: isSelected, hovered: isHovered))
                    .frame(maxWidth: fullWidth ? .infinity : nil)
                    .frame(height: controlHeight - 6)
                    .padding(.horizontal, fullWidth ? 6 : horizontalPadding)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background {
                    if isSelected { selectedPill }
                }
                .onHover { isHovering in
                    if isHovering {
                        hoveredValue = item.value
                    } else if hoveredValue == item.value {
                        hoveredValue = nil
                    }
                }
            }
        }
        .padding(3)
        .background(track)
        .frame(height: controlHeight)
    }

    #if os(macOS)
    private static var capsuleLook: Bool { true }
    private var track: some View {
        Capsule(style: .continuous).fill(Buddy.surfaceSoft)
            .overlay(Capsule(style: .continuous).strokeBorder(Buddy.line, lineWidth: 1))
    }
    #else
    private static var capsuleLook: Bool { false }
    private var track: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.06))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.10),
                        lineWidth: 0.75
                    )
            )
    }
    #endif
}
