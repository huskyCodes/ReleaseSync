import Foundation
import Observation
import ReleaseSyncKit

/// Pointing an app at another repository: paste the right address or search for it, look at what was found, then switch.
@MainActor
@Observable
final class RelinkModel: Identifiable {
    enum Stage: Equatable { case asking, working(String), results([RepoInfo]), found(RepoInfo) }

    let app: SyncApp
    var text = ""
    private(set) var stage = Stage.asking
    private(set) var problem: String?
    /// There are more results than the ones on screen.
    private(set) var canLoadMore = false
    private(set) var isLoadingMore = false
    @ObservationIgnored private var words = ""
    @ObservationIgnored private var page = 1
    private let library: LibraryModel
    /// Makes the switch; returns a problem in plain words, or nil.
    private let apply: (RepoInfo) async -> String?

    init(app: SyncApp, library: LibraryModel, apply: @escaping (RepoInfo) async -> String?) { self.app = app; self.library = library; self.apply = apply }

    var isWorking: Bool { if case .working = stage { return true }; return false }

    /// An address is looked up; anything else is searched for.
    func submit() async {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, !isWorking else { return }
        if let ref = RepoRef.parse(typed) { await run("Looking up \(ref.owner)/\(ref.repo)…") { .found(try await self.lookUp(ref)) } }
        else if typed.contains("://") { stage = .asking; problem = "That doesn't look like a repository address." }
        else { await search() }
    }

    func search() async {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, !isWorking else { return }
        await run("Searching GitHub for “\(words)”…") { [self] in
            let found = try await library.sourceClient.searchPage(words, page: 1)
            if found.items.isEmpty { throw SourceError("Nothing matched “\(words)”. Try other words, or paste the project's address.") }
            self.words = words; page = 1; canLoadMore = found.items.count < found.total
            return .results(found.items)
        }
    }

    func loadMore() async {
        guard case .results(let shown) = stage, canLoadMore, !isLoadingMore else { return }
        isLoadingMore = true; problem = nil
        defer { isLoadingMore = false }
        do {
            let next = try await library.sourceClient.searchPage(words, page: page + 1)
            guard case .results(let now) = stage, now == shown else { return }
            page += 1
            let known = Set(shown.map(\.fullName))
            stage = .results(shown + next.items.filter { !known.contains($0.fullName) })
            canLoadMore = !next.items.isEmpty && page * 24 < min(next.total, 240)
        } catch { problem = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
        await library.meter.update(from: library.sourceClient)
    }

    func choose(_ repo: RepoInfo) { problem = nil; stage = .found(repo) }
    func back() { problem = nil; stage = .asking }

    func confirm() async {
        guard case .found(let repo) = stage else { return }
        stage = .working("Switching repository…"); problem = nil
        if let why = await apply(repo) { problem = why; stage = .found(repo) }
    }

    private func run(_ words: String, _ work: @escaping () async throws -> Stage) async {
        guard !library.isDemo else { problem = "This is a demo, so nothing is looked up."; return }
        stage = .working(words); problem = nil
        await library.prepareClient()
        do { stage = try await work() }
        catch { stage = .asking; problem = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
        await library.meter.update(from: library.sourceClient)
    }

    private func lookUp(_ ref: RepoRef) async throws -> RepoInfo {
        let client = library.sourceClient, found = try await client.resolve(ref)          // a site that isn't one of the well-known three has to be identified first
        return try await client.recentRepo(source: found.source, owner: found.owner, repo: found.repo)
    }
}
