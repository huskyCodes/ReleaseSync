import Foundation

/// The projects a person starred on GitHub, kept between runs so opening the tab costs nothing.
public actor StarsStore {
    struct Saved: Codable, Sendable { var user = ""; var synced = Timestamp.zero; var items: [StarredRepo] = [] }
    static let maxPages = 40

    private let client: SourceClient
    private let blobs: BlobStore?
    private let clock: @Sendable () -> Timestamp
    private let pause: @Sendable () async throws -> Void
    private var saved = Saved()
    private var loaded = false

    public init(client: SourceClient, blobs: BlobStore? = nil, clock: @escaping @Sendable () -> Timestamp = { .now() },
                pause: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .milliseconds(200)) }) {
        self.client = client; self.blobs = blobs; self.clock = clock; self.pause = pause
    }

    /// What was synced last time: whose stars, when, and the projects, newest first.
    public func stars() async -> (user: String, synced: Timestamp, items: [StarredRepo]) {
        if !loaded {
            loaded = true
            if let blobs, let data = try? await blobs.load(), let s = try? JSONDecoder().decode(Saved.self, from: data), saved.user.isEmpty { saved = s }
        }
        return (saved.user, saved.synced, saved.items)
    }

    /// A GitHub user name from whatever was typed: a link to the profile, @name or the name itself. Nil when it can't be one.
    public static func cleanUser(_ text: String) -> String? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = t.range(of: #"^(https?://)?(www\.)?github\.com/"#, options: [.regularExpression, .caseInsensitive]) { t.removeSubrange(r) }
        while t.hasPrefix("@") || t.hasPrefix("/") { t.removeFirst() }
        t = t.split(whereSeparator: { "/?#".contains($0) }).first.map(String.init) ?? ""
        return t.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]{0,38}$"#, options: .regularExpression) == nil ? nil : t
    }

    /// Reads everything the person has starred, 100 at a time. What was saved before is only replaced once all of it has arrived.
    public func sync(_ user: String, progress: @escaping @Sendable (Int) -> Void = { _ in }) async throws -> Int {
        _ = await stars()
        var items: [StarredRepo] = [], seen = Set<String>()
        for page in 1...Self.maxPages {
            let batch = try await client.starred(user, page: page)
            for s in batch where seen.insert(s.repo.fullName.lowercased()).inserted { items.append(s) }
            progress(items.count)
            if batch.count < 100 { break }
            try await pause()
        }
        items = items.enumerated().sorted { a, b in
            let (x, y) = (a.element.at?.ticks ?? 0, b.element.at?.ticks ?? 0)
            return x != y ? x > y : a.offset < b.offset
        }.map(\.element)
        saved = Saved(user: user, synced: clock(), items: items)
        if let blobs, let data = try? JSONEncoder().encode(saved) { try? await blobs.save(data) }
        return items.count
    }

    /// The ones that match what was typed in the filter box: name, description, language or topic.
    public static func filter(_ items: [StarredRepo], _ query: String) -> [StarredRepo] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return items }
        return items.filter { s in
            let r = s.repo
            return r.fullName.localizedCaseInsensitiveContains(q) || (r.description ?? "").localizedCaseInsensitiveContains(q)
                || (r.language ?? "").caseInsensitiveCompare(q) == .orderedSame || r.topics.contains { $0.localizedCaseInsensitiveContains(q) }
        }
    }
}
