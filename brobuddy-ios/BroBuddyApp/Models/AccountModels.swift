import Foundation

struct AccountUser: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let email: String
    let name: String
    let avatarUrl: String
    /// Remaining fair-use messages, when the server reports them.
    let quotaRemaining: Int?
}

struct AccountRequestError: LocalizedError {
    let statusCode: Int
    let message: String
    var errorDescription: String? { message }
}

extension BroBuddyAPIClient {
    func accountRequest<T: Decodable>(
        _ path: String, method: String = "GET", payload: [String: String]? = nil,
        token: String? = nil, settings: ServerConnectionSettings
    ) async throws -> T {
        let body = try payload.map { try JSONEncoder().encode($0) }
        let data = try await performRequest(path: path, method: method, body: body, userToken: token, settings: settings)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(T.self, from: data)
    }
}
