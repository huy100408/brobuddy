import Foundation

// Contract: SETTINGS_CONTRACT.md "Knowledge". Master token only; metadata only, no file contents.

struct KnowledgeNode: Decodable, Equatable, Identifiable, Sendable {
    var id: String
    var label: String
    var kind: String
    var weight: Double
    /// Unix seconds.
    var lastSeen: Double

    enum CodingKeys: String, CodingKey { case id, label, kind, weight, lastSeen = "last_seen" }

    init(id: String, label: String, kind: String = "file", weight: Double = 1, lastSeen: Double = 0) {
        self.id = id; self.label = label; self.kind = kind; self.weight = weight; self.lastSeen = lastSeen
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? id
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "file"
        weight = max(0, try c.decodeIfPresent(Double.self, forKey: .weight) ?? 1)
        lastSeen = try c.decodeIfPresent(Double.self, forKey: .lastSeen) ?? 0
    }

    /// Filesystem path for `file:` ids. nil for notes, tasks and any other opaque id.
    var filePath: String? { id.hasPrefix("file:") ? String(id.dropFirst(5)) : nil }
}

struct KnowledgeEdge: Decodable, Equatable, Sendable {
    var source: String
    var target: String
    var weight: Double

    enum CodingKeys: String, CodingKey { case source, target, weight }

    init(source: String, target: String, weight: Double = 1) {
        self.source = source; self.target = target; self.weight = weight
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        source = try c.decode(String.self, forKey: .source)
        target = try c.decode(String.self, forKey: .target)
        weight = max(0, try c.decodeIfPresent(Double.self, forKey: .weight) ?? 1)
    }
}

struct KnowledgeGraph: Decodable, Equatable, Sendable {
    var nodes: [KnowledgeNode]
    var edges: [KnowledgeEdge]

    init(nodes: [KnowledgeNode] = [], edges: [KnowledgeEdge] = []) { self.nodes = nodes; self.edges = edges }

    enum CodingKeys: String, CodingKey { case nodes, edges }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nodes = try c.decodeIfPresent([KnowledgeNode].self, forKey: .nodes) ?? []
        edges = try c.decodeIfPresent([KnowledgeEdge].self, forKey: .edges) ?? []
    }
}

/// "Reveal in Finder" gate: only an existing path that really lives inside the user's home.
enum KnowledgePath {
    static func revealable(_ path: String?, home: String = NSHomeDirectory(),
                           exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> URL? {
        guard let path, path.hasPrefix("/") else { return nil }
        let url = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        let homeURL = URL(fileURLWithPath: home).standardizedFileURL.resolvingSymlinksInPath()
        let prefix = homeURL.path.hasSuffix("/") ? homeURL.path : homeURL.path + "/"
        guard url.path.hasPrefix(prefix), exists(url.path) else { return nil }
        return url
    }
}

extension BroBuddyAPIClient {
    func getKnowledgeGraph(limit: Int = 200, using settings: ServerConnectionSettings) async throws -> KnowledgeGraph {
        let clamped = min(max(limit, 1), 1000)
        let data = try await performRequest(path: "/api/knowledge/graph?limit=\(clamped)", method: "GET", settings: settings)
        return try JSONDecoder().decode(KnowledgeGraph.self, from: data)
    }
}
