import Foundation

/// Account-scoped chat history transport. The payload types deliberately contain
/// only final user/assistant text; HUD/tool events never enter this service.
@MainActor
enum ChatSyncService {
    struct RemoteMessage: Codable, Sendable {
        let id: String
        let role: String
        let text: String
        let timestamp: Double
    }

    struct RemoteThread: Codable, Sendable {
        let threadId: String
        let title: String
        let messages: [RemoteMessage]
        let clientUpdatedAt: String?
        let version: Int64
        let deletedAt: String?
        let seq: Int64

        var deleted: Bool { deletedAt != nil }
    }

    struct PushResult: Decodable, Sendable {
        let threadId: String
        let status: String
        let version: Int64?
        let seq: Int64?
        let server: RemoteThread?
    }

    static func pull(since: Int64) async throws -> [RemoteThread] {
        var cursor = since
        var all: [RemoteThread] = []
        repeat {
            let data = try await CloudSession.shared.rpcData("chat_sync_pull", body: [
                "p_since": cursor, "p_limit": 100
            ])
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let page = try decoder.decode([RemoteThread].self, from: data)
            all.append(contentsOf: page)
            guard page.count == 100, let newest = page.map(\.seq).max(), newest > cursor else { break }
            cursor = newest
        } while true
        return all
    }

    static func push(_ threads: [[String: Any]]) async throws -> [PushResult] {
        guard !threads.isEmpty else { return [] }
        let data = try await CloudSession.shared.rpcData("chat_sync_push", body: ["p_threads": threads])
        return try JSONDecoder().decode([PushResult].self, from: data)
    }
}
