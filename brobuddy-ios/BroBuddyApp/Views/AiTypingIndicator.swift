import SwiftUI

enum AiTypingVariant {
    case phrases
    case dots
}

/// SwiftUI port of wensity `AiTypingIndicator` (phrases + elapsed, or bouncing dots).
struct AiTypingIndicator: View {
    var phrases: [String] = ["Thinking"]
    var showElapsed: Bool = false
    var variant: AiTypingVariant = .phrases
    var label: String = "Typing"

    @State private var startedAt = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.08)) { timeline in
            let now = timeline.date
            HStack(spacing: 8) {
                if variant == .dots {
                    dots(at: now)
                    Text(label)
                        .font(BroBuddyHUD.mono(11))
                        .foregroundColor(BroBuddyHUD.cyan)
                } else {
                    Text(currentPhrase(at: now))
                        .font(BroBuddyHUD.mono(11))
                        .foregroundColor(BroBuddyHUD.cyan)
                    if showElapsed {
                        Text(elapsed(at: now))
                            .font(BroBuddyHUD.mono(10))
                            .foregroundColor(BroBuddyHUD.muted)
                            .monospacedDigit()
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(BroBuddyHUD.void.opacity(0.62))
            .overlay(Rectangle().stroke(BroBuddyHUD.cyan.opacity(0.4), lineWidth: 1))
        }
        .onAppear { startedAt = Date() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(variant == .dots ? label : (phrases.first ?? "Thinking"))
    }

    private func currentPhrase(at now: Date) -> String {
        let list = phrases.isEmpty ? ["Thinking"] : phrases
        let idx = Int(now.timeIntervalSince(startedAt) / 1.6) % list.count
        return list[idx]
    }

    private func elapsed(at now: Date) -> String {
        let sec = max(0, Int(now.timeIntervalSince(startedAt)))
        return String(format: "%d:%02d", sec / 60, sec % 60)
    }

    private func dots(at now: Date) -> some View {
        let t = now.timeIntervalSinceReferenceDate
        return HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(BroBuddyHUD.cyan)
                    .frame(width: 5, height: 5)
                    .offset(y: CGFloat(sin(t * 6 + Double(i) * 0.7)) * -3)
            }
        }
    }
}
