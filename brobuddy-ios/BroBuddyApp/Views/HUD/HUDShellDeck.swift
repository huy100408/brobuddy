import SwiftUI

// MARK: - Greeting + conversation deck

extension HUDShellView {
    @ViewBuilder
    func tacticalDeck(compact: Bool, geo: GeometryProxy) -> some View {
        if chatHidden || (lastUser.isEmpty && lastVoice.isEmpty && !isRun) {
            VStack {
                Text(greeting)
                    .font(.system(size: 17, weight: .medium, design: .default))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 9)
                    .padding(.horizontal, 20)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
                    .shadow(color: Color.black.opacity(0.12), radius: 10, y: 3)
                    .padding(.top, compact ? 40 : 56)
                Spacer()
            }
            .frame(maxWidth: .infinity)
            .allowsHitTesting(false)
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: compact ? 12 : 16) {
                    if !typedUser.isEmpty {
                        HStack {
                            Text(typedUser)
                                .font(.system(size: 14.5, weight: .medium, design: .default))
                                .foregroundColor(.primary)
                                .padding(.vertical, 10)
                                .padding(.horizontal, 16)
                                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                                )
                                .shadow(color: Color.black.opacity(0.12), radius: 8, y: 3)
                            Spacer(minLength: 0)
                        }
                    }
                    if !typedResp.isEmpty {
                        HStack(alignment: .top, spacing: 10) {
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 8, height: 8)
                                .padding(.top, 6)
                            Text(typedResp)
                                .font(.system(size: 14.5, weight: .regular, design: .default))
                                .foregroundColor(.primary)
                                .lineSpacing(5)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 12)
                        .padding(.horizontal, 16)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(Color.accentColor.opacity(0.22), lineWidth: 1)
                        )
                        .shadow(color: Color.black.opacity(0.15), radius: 10, y: 4)
                    } else if orbState == .thinking || orbState == .speaking {
                        // Native frosted typing bubble directly in the conversation feed (Apple HIG)
                        HStack(alignment: .center, spacing: 10) {
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 8, height: 8)
                            TypingDotsAnimation()
                                .padding(.vertical, 4)
                        }
                        .padding(.vertical, 10)
                        .padding(.horizontal, 16)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(Color.accentColor.opacity(0.22), lineWidth: 1)
                        )
                        .shadow(color: Color.black.opacity(0.15), radius: 10, y: 4)
                        .transition(.opacity.combined(with: .scale(scale: 0.95)))
                    }
                    resultCards(compact: compact)
                }
                .padding(.leading, compact ? 14 : 36)
                .padding(.top, compact ? 56 : 72)
                .padding(.trailing, compact ? 14 : 24)
                .padding(.bottom, compact ? 88 : 100)
                .frame(maxWidth: compact ? .infinity : min(geo.size.width * 0.55, 580), alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}
