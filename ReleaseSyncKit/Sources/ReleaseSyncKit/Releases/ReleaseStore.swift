import Foundation

/// Somewhere a small amount of data can be kept between runs. The Mac app keeps it encrypted; tests keep it in memory.
public protocol BlobStore: Sendable {
    func load() async throws -> Data?
    func save(_ data: Data) async throws
}

public actor MemoryBlobStore: BlobStore {
    public private(set) var data: Data?
    public private(set) var saves = 0
    public init(data: Data? = nil) { self.data = data }
    public func load() async throws -> Data? { data }
    public func save(_ d: Data) async throws { data = d; saves += 1 }
}

/// One release as remembered, kept so older versions can be browsed without another request.
public struct ReleaseSummary: Codable, Equatable, Sendable {
    public var tag = ""
    public var name: String?
    public var notes: String?
    public var published: Timestamp?
    public var prerelease = false
    public var url: String?
    public var assets: [AssetInfo] = []
    public init() {}
}

/// What a project's page said last time.
public struct RepoMeta: Codable, Equatable, Sendable {
    public var description: String?
    public var language: String?
    public var stars = 0
    public var topics: [String] = []
    public var avatarUrl: String?
    public var fetched = Timestamp.zero
    public init() {}
}

/// Everything remembered about one tracked app's releases.
public struct AppRelease: Codable, Equatable, Sendable {
    public var etag: String?
    public var latestTag: String?
    public var latestName: String?
    public var latestNotes: String?
    public var latestPublished: Timestamp?
    public var latestPrerelease = false
    public var releaseUrl: String?
    /// The downloads of the latest release.
    public var assets: [AssetInfo] = []
    /// The most recent releases, newest first.
    public var releases: [ReleaseSummary] = []
    public var lastChecked: Timestamp?
    public var lastError: String?
    /// The project's page answered "not found": it may have moved or been removed. (Optional so data saved by earlier versions still opens.)
    public var repoMissing: Bool?
    public var meta: RepoMeta?
    public init() {}

    public var hasRelease: Bool { !(latestTag ?? "").isEmpty }
}

/// An app to check.
public struct CheckTarget: Equatable, Sendable {
    public var key: String
    public var source: String
    public var owner: String
    public var repo: String
    public var includePrereleases: Bool
    /// Follow the newest commit instead of releases.
    public var trackSource: Bool
    public init(key: String, source: String, owner: String, repo: String, includePrereleases: Bool = false, trackSource: Bool = false) {
        self.key = key; self.source = source; self.owner = owner; self.repo = repo; self.includePrereleases = includePrereleases; self.trackSource = trackSource
    }
}

public struct CheckSummary: Equatable, Sendable {
    public var checked = 0
    public var unchanged = 0
    public var failed = 0
    /// The checking stopped early to protect GitHub's allowance.
    public var stoppedEarly = false
    public var firstError: String?
    public var skipped = 0
    /// The person stopped it.
    public var cancelled = false
}

/// Remembers each tracked app's releases and checks them, politely: conditional requests (an unchanged project costs nothing against GitHub's
/// allowance), a few at a time, and a stop before the allowance runs out.
public actor ReleaseStore {
    /// Details about a project (description, stars, avatar) are refreshed this often.
    public static let metaLife = Timestamp.days(7)
    /// A check that is not asked for by hand skips an app that was looked at more recently than this.
    public static let automaticInterval = Timestamp.hours(1) / 4
    /// GitHub requests stop when fewer than this many are left in the hour.
    public static let reserve = 40

    private var entries: [String: AppRelease] = [:]
    private let client: SourceClient
    private let blobs: BlobStore?
    private var loaded = false
    private var running = false
    private var cancelled = false

    public init(client: SourceClient, blobs: BlobStore? = nil) { self.client = client; self.blobs = blobs }

    // MARK: remembered data

    public func load() async {
        guard !loaded else { return }
        loaded = true
        guard let blobs, let data = try? await blobs.load(), let decoded = try? JSONDecoder().decode([String: AppRelease].self, from: data) else { return }
        entries = decoded
    }

    public func all() -> [String: AppRelease] { entries }
    public func entry(_ key: String) -> AppRelease? { entries[key] }

    private func save() async {
        guard let blobs, let data = try? JSONEncoder().encode(entries) else { return }
        try? await blobs.save(data)
    }

    /// The next check asks for everything in full instead of only what changed. What is known stays until then.
    public func forget() async {
        await load()
        for key in entries.keys { entries[key]!.etag = nil; entries[key]!.meta?.fetched = .zero }
        await save()
    }

    // MARK: checking

    /// The release to treat as the latest one.
    public static func select(_ releases: [ReleaseInfo], includePrereleases: Bool) -> ReleaseInfo? {
        let usable = releases.filter { !$0.draft && (includePrereleases || !$0.prerelease) }
        return usable.first { !VersionUtil.isOneOff($0.tag) } ?? usable.first       // a throwaway build of work in progress isn't what people mean by the latest version
    }

    static func apply(_ releases: [ReleaseInfo], to entry: inout AppRelease, includePrereleases: Bool) {
        guard let rel = select(releases, includePrereleases: includePrereleases) else {
            entry.lastError = releases.isEmpty ? "No releases have been published for this repository. You can follow its source code instead." : "No stable releases yet. Turn on pre-releases to track the newest build."
            return
        }
        entry.latestTag = rel.tag; entry.latestName = rel.name; entry.latestNotes = rel.body.map { String($0.prefix(3000)) }
        entry.latestPublished = rel.publishedAt; entry.latestPrerelease = rel.prerelease; entry.releaseUrl = rel.htmlUrl
        entry.assets = rel.assets.filter { $0.state != "uploading" }
        entry.releases = releases.filter { !$0.draft && !$0.tag.isEmpty }.prefix(15).map { r in
            var s = ReleaseSummary()
            s.tag = r.tag; s.name = r.name; s.notes = r.body.map { String($0.prefix(3000)) }; s.published = r.publishedAt; s.prerelease = r.prerelease; s.url = r.htmlUrl
            s.assets = r.assets.filter { $0.state != "uploading" }
            return s
        }
        entry.lastError = nil
    }

    /// Forgets one app's saved releases (it now follows another project, or its source code), keeping nothing that could be mistaken for the new one.
    public func reset(_ key: String) async { entries[key] = nil; await save() }

    /// Looks at one app right away, whether or not a full check is running (adding an app and pressing its own Check button use this).
    public func checkOne(_ target: CheckTarget, now: Timestamp = .now()) async -> Result<AppRelease, Error> {
        await load()
        let outcome = await Self.look(target, entries[target.key] ?? AppRelease(), client: client, manual: true, now: now)
        entries[target.key] = outcome.entry
        await save()
        if let error = outcome.error { return .failure(error) }
        return .success(outcome.entry)
    }

    static func missingText(_ t: CheckTarget) -> String {
        "\(t.owner)/\(t.repo) can't be found any more. It may have moved or been removed. If you know where it went, choose Change repository below. Your installed copy isn't affected."
    }

    private static func look(_ target: CheckTarget, _ current: AppRelease, client: SourceClient, manual: Bool, now: Timestamp) async -> (entry: AppRelease, notModified: Bool, error: Error?) {
        var entry = current
        do {
            // details about the project are fetched once, then now and then
            if entry.meta == nil || now.ticks - entry.meta!.fetched.ticks > metaLife {
                if let info = try? await client.repo(source: target.source, owner: target.owner, repo: target.repo) {
                    var m = RepoMeta()
                    m.description = info.description; m.language = info.language; m.stars = info.stars; m.topics = info.topics; m.fetched = now
                    m.avatarUrl = info.avatarUrl
                    entry.meta = m
                } else if entry.meta == nil { var m = RepoMeta(); m.fetched = now; entry.meta = m }       // don't ask again at once
            }
            let etag = manual || !entry.hasRelease ? nil : entry.etag
            let result = target.trackSource ? try await client.sourceCode(source: target.source, owner: target.owner, repo: target.repo)
                                            : try await client.releases(source: target.source, owner: target.owner, repo: target.repo, etag: etag)
            if result.notModified { entry.lastError = nil }
            else { entry.etag = result.etag; apply(result.releases, to: &entry, includePrereleases: target.includePrereleases || target.trackSource) }
            entry.repoMissing = false
            entry.lastChecked = now
            return (entry, result.notModified, nil)
        } catch {
            entry.repoMissing = (error as? SourceError)?.status == 404
            entry.lastError = entry.repoMissing == true ? missingText(target) : error.localizedDescription
            entry.lastChecked = now
            return (entry, false, error)
        }
    }

    /// Checks the apps for new releases. `manual` ignores how recently an app was looked at and its saved ETag.
    /// `progress` is told how many have finished. Safe to call while another check runs: the second call does nothing.
    /// `keep` names every app in the library, so data about the ones not being checked (hidden apps, say) isn't forgotten.
    /// Stops the check that is under way: the few requests already sent finish, the rest are not made.
    public func stopChecking() { if running { cancelled = true } }

    public func check(_ targets: [CheckTarget], keep: Set<String>? = nil, manual: Bool, concurrency: Int = 4, now: Timestamp = .now(), progress: (@Sendable (Int, Int) -> Void)? = nil) async -> CheckSummary {
        await load()
        var summary = CheckSummary()
        guard !running else { return summary }
        running = true; cancelled = false
        defer { running = false }

        // forget apps that are no longer in the library
        let wanted = (keep ?? []).union(targets.map(\.key))
        for k in entries.keys where !wanted.contains(k) { entries[k] = nil }

        let queue = targets.filter { t in
            guard !manual, let last = entries[t.key]?.lastChecked, entries[t.key]?.lastError == nil else { return true }
            return now.ticks - last.ticks >= Self.automaticInterval
        }
        summary.skipped = targets.count - queue.count
        var next = 0, done = 0, stop = false
        let width = max(1, min(concurrency, 8))

        await withTaskGroup(of: (String, Result<AppRelease, Error>, Bool).self) { group in
            func launch() async -> Bool {
                guard next < queue.count, !stop, !cancelled else { return false }
                // a polite stop before GitHub's hourly allowance is gone
                let rate = await client.rate
                if rate.remaining >= 0 && rate.remaining < Self.reserve && queue[next].source == "github" {
                    stop = true; summary.stoppedEarly = true
                    summary.firstError = "GitHub's allowance for requests is nearly used up, so checking paused. It resets at \(rate.reset.map { $0.formatted(date: .omitted, time: .shortened) } ?? "the top of the hour")."
                    return false
                }
                let target = queue[next]; next += 1
                let current = entries[target.key] ?? AppRelease()
                group.addTask { [client] in
                    let r = await Self.look(target, current, client: client, manual: manual, now: now)
                    if let error = r.error { return (target.key, .failure(error), false) }
                    return (target.key, .success(r.entry), r.notModified)
                }
                return true
            }

            for _ in 0..<width { _ = await launch() }
            while let (key, result, notModified) = await group.next() {
                done += 1
                switch result {
                case .success(let entry): entries[key] = entry; summary.checked += 1; if notModified { summary.unchanged += 1 }
                case .failure(let error):
                    var entry = entries[key] ?? AppRelease()
                    entry.repoMissing = (error as? SourceError)?.status == 404
                    entry.lastError = entry.repoMissing == true ? targets.first { $0.key == key }.map(Self.missingText) : error.localizedDescription
                    entry.lastChecked = now; entries[key] = entry
                    summary.failed += 1
                    if summary.firstError == nil { summary.firstError = error.localizedDescription }
                    if (error as? SourceError)?.rateLimited == true { stop = true; summary.stoppedEarly = true }
                }
                progress?(done, queue.count)
                _ = await launch()
            }
        }
        summary.cancelled = cancelled
        await save()
        return summary
    }
}
