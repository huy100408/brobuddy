#if os(macOS)
import AppKit
import SwiftUI

/// Latest wins. Never queue missed prompts or replay an action on reconnect.
@MainActor
final class SuggestionSlot {
    private let lifetime: TimeInterval
    private var expiry: Task<Void, Never>?
    private(set) var current: CompanionSuggestion?
    var changed: ((CompanionSuggestion?) -> Void)?

    init(lifetime: TimeInterval = 12) { self.lifetime = lifetime }

    func show(_ suggestion: CompanionSuggestion?) {
        expiry?.cancel()
        current = suggestion
        changed?(suggestion)
        guard let suggestion else { return }
        expiry = Task { [weak self, lifetime] in
            do { try await Task.sleep(for: .seconds(lifetime)) } catch { return }
            _ = self?.consume(suggestion)
        }
    }

    func consume(_ suggestion: CompanionSuggestion) -> Bool {
        guard current?.id == suggestion.id else { return false }
        show(nil)
        return true
    }
}

struct CompanionSuggestionView: View {
    let suggestion: CompanionSuggestion
    let vi: Bool
    let choose: (CompanionSuggestion.Action?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                // BroBuddy's own face, not a generic glyph.
                BuddyMascot(pose: .normal, size: 28, animated: false, portrait: true).accessibilityHidden(true)
                Text(verbatim: suggestion.title).font(Buddy.display(14.5, .bold)).foregroundStyle(Buddy.ink).lineLimit(1)
                Spacer()
                Button { choose(nil) } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Buddy.inkSoft)
                        .frame(width: 22, height: 22).background(Circle().fill(Buddy.surfaceSoft))
                }
                .buttonStyle(.plain).accessibilityLabel(Phase4.tr(vi, "Dismiss", "Đóng"))
            }
            Text(verbatim: suggestion.body).font(Buddy.text(13)).foregroundStyle(Buddy.inkSoft)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 6) {
                ForEach(Array(suggestion.actions.enumerated()), id: \.element.id) { index, action in
                    BuddyButton(title: action.label, style: index == 0 ? .primary : .secondary) { choose(action) }
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(14).frame(width: 266)
        .buddySurface(radius: 20)
        .padding(10) // room for the soft shadow inside the borderless panel
    }
}
#endif
