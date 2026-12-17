import SwiftUI

/// Re-renders only itself when the screen client publishes (frame count, fps, latency).
/// Parents hold the client as a plain reference so a 20 Hz frame tick never re-runs
/// their (large) bodies; only the few labels that show stream stats observe it.
struct ObserveScreen<Content: View>: View {
    @ObservedObject var client: ScreenWebSocketClient
    @ViewBuilder var content: (ScreenWebSocketClient) -> Content

    var body: some View { content(client) }
}
