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
            let found = try await library.sourceClient.search(words + " archived:false", sort: "stars", perPage: 10)
            if found.isEmpty { throw SourceError("Nothing matched “\(words)”. Try other words, or paste the project's address.") }
            return .results(found)
        }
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

    /// A site that isn't one of the well-known three is tried as a Forgejo site first, then as a GitLab one.
    private func lookUp(_ ref: RepoRef) async throws -> RepoInfo {
        let client = library.sourceClient
        guard ref.source.hasPrefix("unknown:") else { return try await client.repo(source: ref.source, owner: ref.owner, repo: ref.repo) }
        let host = String(ref.source.dropFirst("unknown:".count))
        guard SourceClient.isUsableHost(host) else { throw SourceError("\(host) isn't an address ReleaseSync can read.") }
        if let info = try? await client.repo(source: "forgejo:" + host, owner: ref.owner, repo: ref.repo) { return info }
        let path = (ref.fullPath ?? "\(ref.owner)/\(ref.repo)").split(separator: "/").map(String.init)
        do { return try await client.repo(source: "gitlab:" + host, owner: path.dropLast().joined(separator: "/"), repo: path.last ?? ref.repo) }
        catch { throw SourceError("Couldn't find that project on \(host). ReleaseSync can read GitHub, GitLab, Codeberg and sites that run Forgejo or GitLab.") }
    }
}
