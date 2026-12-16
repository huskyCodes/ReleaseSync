import Foundation
import Observation
import ReleaseSyncKit

/// The project details window (the Windows `RepoDialog`): what a project is, how it is doing, what it publishes, and its README.
/// What a list already knows is shown at once; only what is missing is asked for.
@MainActor
@Observable
final class RepoDetailsModel {
    struct Details: Equatable {
        var info: RepoInfo
        /// What has been published, newest first. Nil while it is being read.
        var releases: [ReleaseInfo]?
        /// The README as plain text, empty when there is none. Nil while it is being read.
        var readme: String?
        /// Why the releases or the README couldn't be read.
        var problem: String?
        var hints: [ProjectHint] = []

        var latest: ReleaseInfo? { releases.flatMap { ReleaseStore.select($0, includePrereleases: false) ?? $0.first } }
    }

    enum Stage: Equatable { case closed, loading(String), shown(Details), failed(String) }

    private(set) var stage = Stage.closed
    private(set) var limitReached = false
    /// An app from Scan Mac this project may belong to (passed on to the Add window).
    private(set) var existing: ScannedApp?
    var showsHints: () -> Bool = { true }

    private let library: LibraryModel
    private let toasts: Toasts
    private var wanted: RepoInfo?
    private var lookup = 0

    init(library: LibraryModel, toasts: Toasts) { self.library = library; self.toasts = toasts }

    #if DEBUG
    func show(demo details: Details) { stage = .shown(details) }
    #endif

    var isOpen: Bool { stage != .closed }
    func close() { lookup += 1; stage = .closed; existing = nil }
    func retry() async { if let wanted { await open(wanted, existing: existing) } }

    func open(_ item: TryLaterItem) async { await open(item.info) }

    func open(_ repo: RepoInfo, existing: ScannedApp? = nil) async {
        guard !library.isDemo else { toasts.show("This is a demo, so nothing is looked up.", .info); return }
        lookup += 1
        let mine = lookup
        wanted = repo; self.existing = existing; limitReached = false
        stage = .loading("Loading \(repo.fullName)…")
        await library.prepareClient()
        let client = library.sourceClient
        do {
            // lists from GitHub come with everything the project's page says; the rest only with a summary
            let info = repo.createdAt != nil ? repo : try await client.recentRepo(source: repo.source, owner: repo.ownerLogin, repo: repo.name)
            guard mine == lookup else { return }
            stage = .shown(Details(info: info))
            refreshHints(owner: nil)
            let askOwner = showsHints() && !(0...15).contains(library.meter.status.remaining)          // left out when few requests are left
            async let releases = Self.releases(client, info)
            async let readme = Self.readme(client, info)
            async let owner = Self.owner(client, info, wanted: askOwner)
            let (r, problem) = await releases
            change(mine) { $0.releases = r; $0.problem = problem }
            let text = await readme
            change(mine) { $0.readme = text.text; $0.problem = $0.problem ?? text.problem }
            let o = await owner
            if mine == lookup { refreshHints(owner: o) }
        } catch {
            guard mine == lookup else { return }
            limitReached = (error as? SourceError)?.rateLimited == true
            stage = .failed(error.localizedDescription)
        }
        await library.meter.update(from: client)
    }

    private func change(_ mine: Int, _ edit: (inout Details) -> Void) {
        guard mine == lookup, case .shown(var d) = stage else { return }
        edit(&d)
        stage = .shown(d)
    }

    private func refreshHints(owner: UserInfo?) {
        guard showsHints() else { return }
        change(lookup) { $0.hints = ProjectHint.about($0.info, latest: $0.latest, owner: owner) }
    }

    private nonisolated static func releases(_ client: SourceClient, _ info: RepoInfo) async -> (list: [ReleaseInfo], problem: String?) {
        do { return (try await client.recentReleases(source: info.source, owner: info.ownerLogin, repo: info.name).releases.filter { !$0.draft && !$0.tag.isEmpty }, nil) }
        catch let e as SourceError where e.status == 404 { return ([], nil) }
        catch { return ([], error.localizedDescription) }
    }

    private nonisolated static func readme(_ client: SourceClient, _ info: RepoInfo) async -> (text: String, problem: String?) {
        guard info.source == "github" else { return ("", nil) }
        do { return (Fmt.stripMarkdown(try await client.readme(owner: info.ownerLogin, repo: info.name), max: 6000), nil) }
        catch { return ("", error.localizedDescription) }
    }

    private nonisolated static func owner(_ client: SourceClient, _ info: RepoInfo, wanted: Bool) async -> UserInfo? {
        wanted && info.source == "github" ? try? await client.user(info.ownerLogin) : nil
    }
}

extension TryLaterItem {
    /// The item as a project, with the little that was saved about it.
    var info: RepoInfo {
        var i = RepoInfo()
        i.source = source; i.ownerLogin = owner; i.name = repo; i.fullName = fullName
        i.description = description; i.language = language; i.stars = stars; i.avatarUrl = avatarUrl; i.topics = topics ?? []
        return i
    }
}
