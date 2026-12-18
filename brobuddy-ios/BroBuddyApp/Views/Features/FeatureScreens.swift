#if os(macOS)
import SwiftUI

enum FeatureScreens {
    @MainActor @ViewBuilder
    static func view(for destination: FeatureDestination, session: DesktopSessionServices) -> some View {
        FeatureHost(destination: destination, session: session, agent: session.agentClient)
    }
}

/// Keep the desktop chat connection and the original approval modal. The feature
/// contract has no shell router, so Today pushes its quick actions in this pane.
private struct FeatureHost: View {
    let destination: FeatureDestination
    let session: DesktopSessionServices
    @ObservedObject var agent: AgentWebSocketClient
    @ObservedObject private var stream = FeatureStream.shared
    @AppStorage("jarvis.appLanguage") private var language = "en"
    @State private var settings: ServerConnectionSettings?
    @State private var jump: TodayJump?
    @State private var canDraw = false
    @State private var voice = DesktopVoiceBridge.shared.status
    @StateObject private var reminders = RemindersModel()

    private var recent: [FeatureActivity] { FeatureActivity.recent(in: agent.chatThreads, runs: stream.runs) }
    private var context: FeatureContext {
        FeatureContext(settings: settings ?? ServerConnectionSettings(), vi: LanguageManager.normalize(language) == "vi")
    }

    var body: some View {
        VStack(spacing: 0) {
            if let jump, settings != nil {
                HStack {
                    Button { self.jump = nil } label: {
                        Label(context.t("Today", "Hôm nay"), systemImage: "chevron.left")
                    }.buttonStyle(FeatureActionStyle()).keyboardShortcut("[", modifiers: .command)
                    Spacer()
                }.padding(.horizontal, 24).padding(.vertical, 8)
                switch jump {
                case .find: page(.findIt)
                case .record: page(.macros)
                case .screen: FeatureLiveScreen(agent: agent, settings: context.settings)
                case .approvals: approvals
                }
            } else if settings != nil {
                page(destination)
            } else {
                FeatureNotice(message: context.loading, pose: .working).padding(24)
            }
        }
        .onAppear {
            let companion = session.companion
            stream.observe(agent) { [weak companion] in companion?.panel != nil }
            canDraw = companion.panel != nil
            var saved = KeychainHelper.loadConnectionSettings()
            PairingStore.applyIfValid(to: &saved)
            settings = saved
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            canDraw = session.companion.panel != nil
        }
    }

    @ViewBuilder private func page(_ target: FeatureDestination) -> some View {
        switch target {
        case .findIt:
            FindItScreen(c: context, find: stream.find, recent: recent.filter { $0.kind == .find },
                         connected: agent.macLinked, ready: agent.executionState == .idle,
                         canDraw: canDraw, enable: {
                session.companion.setEnabled(true)
                canDraw = session.companion.panel != nil
            }, ask: { question in
                canDraw = session.companion.panel != nil
                if canDraw { stream.ask(question, vi: context.vi) }
            })
        case .macros:
            MacroStudioScreen(c: context, stream: stream, connected: agent.macLinked,
                              owner: agent.cloudAccountID, offerRecording: jump == .record)
        case .packs: PacksScreen(c: context, connected: agent.macLinked)
        case .knowledge: KnowledgeScreen(c: context)
        case .shield: ShieldScreen(c: context, revision: stream.shieldRevision)
        case .today:
            TodayScreen(c: context, connected: agent.macLinked, voice: voice,
                        pending: agent.pendingApprovals.count, recent: recent, jump: { jump = $0 },
                        reminders: agent.macLinked ? reminders : nil)
                .onReceive(DesktopVoiceBridge.shared.$status.removeDuplicates()) { voice = $0 }
                .onAppear { reminders.attach(settings: context.settings, vi: context.vi) }
        }
    }

    private var approvals: some View {
        FeaturePage { _ in
            FeatureTitle(eyebrow: context.t("Today", "Hôm nay"), title: context.t("Pending approvals", "Yêu cầu đang chờ duyệt"),
                         detail: context.t("Use the approval window to respond. Requests appear one at a time.",
                                           "Trả lời trong cửa sổ phê duyệt. Mỗi lần sẽ hiện một yêu cầu."))
            if agent.pendingApprovals.isEmpty {
                FeatureNotice(message: context.t("Nothing waiting for approval.", "Không có yêu cầu nào đang chờ."), pose: .success)
            }
            ForEach(agent.pendingApprovals) { request in
                BuddyCard {
                    Text(context.t(BuddyToolLabel.text(for: request.toolName, .running, vi: false),
                                   BuddyToolLabel.text(for: request.toolName, .running, vi: true)))
                        .font(Buddy.display(18)).help(request.toolName)
                    Text(verbatim: request.reason).featureNote()
                }
            }
        }
    }
}

private struct FeatureLiveScreen: View {
    let agent: AgentWebSocketClient
    let settings: ServerConnectionSettings
    @State private var screen = ScreenWebSocketClient()
    var body: some View {
        LiveScreenView(screenClient: screen, agentClient: agent, settings: settings)
    }
}
#endif
