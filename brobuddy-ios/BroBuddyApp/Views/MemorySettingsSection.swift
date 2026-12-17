import SwiftUI

struct MemoryFact: Decodable, Identifiable, Sendable {
    let id: String
    let text: String
    let category: String
}

private struct MemoryListPayload: Decodable { let memories: [MemoryFact] }

/// Long-term memories BroBuddy keeps on the computer (never synced). Lists and deletes through /api/memory.
struct MemorySettingsCard: View {
    let settings: ServerConnectionSettings

    @State private var facts: [MemoryFact] = []
    @State private var status = ""
    @State private var busy = false
    @State private var confirmClear = false
    private let api = BroBuddyAPIClient()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Facts BroBuddy remembers about you, your projects and preferences. Stored only on your computer. Say \"remember…\" or \"forget…\" to change them.")
                .font(.callout).foregroundStyle(.secondary)
            if facts.isEmpty && status.isEmpty {
                Label("Nothing remembered yet.", systemImage: "brain")
            }
            ForEach(facts) { fact in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(fact.text)
                        Text(fact.category.capitalized).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(role: .destructive) { Task { await delete(fact.id) } } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .disabled(busy)
                }
            }
            HStack {
                Button("Refresh") { Task { await load() } }.disabled(busy)
                Spacer()
                Button("Forget everything", role: .destructive) { confirmClear = true }
                    .disabled(busy || facts.isEmpty)
            }
            if !status.isEmpty {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
        }
        .task { await load() }
        .confirmationDialog("Forget every memory?", isPresented: $confirmClear) {
            Button("Forget everything", role: .destructive) { Task { await delete(nil) } }
        } message: {
            Text("This cannot be undone.")
        }
    }

    private func load() async {
        busy = true
        defer { busy = false }
        do {
            let data = try await api.performRequest(path: "/api/memory", method: "GET", settings: settings)
            facts = try JSONDecoder().decode(MemoryListPayload.self, from: data).memories
            status = ""
        } catch {
            status = "Couldn't load memories. Is your computer connected?"
        }
    }

    private func delete(_ id: String?) async {
        busy = true
        let path = id.map { "/api/memory/\($0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? $0)" } ?? "/api/memory"
        do {
            _ = try await api.performRequest(path: path, method: "DELETE", settings: settings)
        } catch {
            status = "Couldn't delete. Try again."
        }
        busy = false
        await load()
    }
}
