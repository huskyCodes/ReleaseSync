import Foundation
import Observation
import ReleaseSyncKit

/// What the Discover page shows: browsing (a list of projects for a mode and category), the results of a search, or everything from one developer.
/// Lists are built a few at a time so GitHub is asked as little as possible. The Mac-download check (about one request per project, remembered
/// for three days) only runs for the projects that are about to be shown.
@MainActor
@Observable
final class DiscoverModel {
    enum Showing: Equatable { case browse, search(String), owner(String) }

    enum SearchSort: String, CaseIterable { case best = "Best match", stars = "Most stars", updated = "Recently updated"
        var key: String? { switch self { case .best: return nil; case .stars: return "stars"; case .updated: return "updated" } }
    }

    private(set) var items: [DiscoverItem] = []
    private(set) var isBusy = false
    private(set) var error: String?
    /// The error is GitHub's allowance being used up: waiting or adding a token helps, trying again doesn't.
    private(set) var limitReached = false
    /// Why the list is empty when nothing went wrong.
    private(set) var notice: String?
    private(set) var status = ""
    private(set) var canLoadMore = false
    private(set) var isDemo = false
    private(set) var hasToken = false

    private(set) var showing = Showing.browse
    /// How many projects match the search in all.
    private(set) var total = 0
    private(set) var searchSort = SearchSort.best
    private(set) var profile: UserInfo?
    /// The app on this Mac a project is being picked for (opened from Scan Mac).
    private(set) var choosingFor: ScannedApp?
    private(set) var starsQuery = ""
    private(set) var hasStars = false

    /// Set where the models are put together: getting the token ready, going to the Discover page, and telling the person something.
    var prepare: () async -> Void = {}
    var showPage: () -> Void = {}
    var say: (String, Toasts.Toast.Kind) -> Void = { _, _ in }
    var note: (String) -> Void = { _ in }

    private let service: DiscoverService
    private let stars: StarsStore
    private let client: SourceClient
    private let prefs: ViewPrefs
    private let meter: RateMeter
    private var ordered: [RepoInfo] = []
    private var starredAt: [String: Timestamp] = [:]
    private var next = 0
    private var page = 1
    private var baseline: DiscoverService.Baseline?
    private var filtering = false
    private var task: Task<Void, Never>?
    private var generation = 0
    private var prefetchTask: Task<Void, Never>?
    private var prefetchTag: String?
    /// How long background preparing waits between checks that the person's own searches have finished (tests make it short).
    var prefetchPause: Duration = .milliseconds(1500)
    /// How long typing in the stars filter has to stop before the list follows.
    var typingPause: Duration = .milliseconds(350)

    init(client: SourceClient, prefs: ViewPrefs, meter: RateMeter, blobs: BlobStore? = nil, starBlobs: BlobStore? = nil) {
        self.client = client; self.prefs = prefs; self.meter = meter
        self.service = DiscoverService(client: client, blobs: blobs)
        self.stars = StarsStore(client: client, blobs: starBlobs)
    }

    /// Made-up projects to look at without an account.
    init(showing items: [DiscoverItem], client: SourceClient, prefs: ViewPrefs, meter: RateMeter) {
        self.client = client; self.prefs = prefs; self.meter = meter
        self.service = DiscoverService(client: client)
        self.stars = StarsStore(client: client)
        self.items = items; self.isDemo = true; self.hasToken = true
        self.status = "\(items.count) shown  ·  updated 4 minutes ago  ·  movement vs yesterday"
    }

    #if DEBUG
    /// Puts made-up results on the page (the demo and the screenshots).
    func show(demo showing: Showing, items: [DiscoverItem], total: Int = 0, profile: UserInfo? = nil, status: String = "", choosingFor: ScannedApp? = nil, notice: String? = nil, error: String? = nil, limit: Bool = false, hasToken: Bool = true) {
        self.showing = showing; self.items = items; self.total = total; self.profile = profile; self.status = status; self.choosingFor = choosingFor; self.notice = notice; self.error = error; limitReached = limit
        self.hasToken = hasToken; canLoadMore = total > items.count; hasStars = showing == .browse && !items.isEmpty
    }
    #endif

    private var firstBatch: Int { prefs.discoverLight ? 15 : 36 }
    private var checksMac: Bool { prefs.discoverMacOnly && hasToken && !meter.isTight }

    /// Runs one piece of loading, replacing whatever was running. `work` must check for cancellation after each wait, before it changes anything.
    private func run(_ text: String, clear: Bool = true, _ work: @escaping (DiscoverModel) async throws -> Void) {
        task?.cancel()
        generation += 1
        let mine = generation
        if clear { items = []; ordered = []; next = 0; page = 1 }
        error = nil; limitReached = false; notice = nil; isBusy = true; canLoadMore = false; status = text
        task = Task { [weak self] in
            guard let self else { return }
            await prepare()
            let token = await client.hasToken
            guard mine == generation else { return }
            hasToken = token
            do { try await work(self) }
            catch is CancellationError { return }
            catch {
                guard mine == generation else { return }
                self.error = error.localizedDescription; limitReached = (error as? SourceError)?.rateLimited == true; status = ""
            }
            if mine == generation { isBusy = false; await meter.update(from: client) }
        }
    }

    // MARK: browsing

    /// Opens the list for the current mode and category (from what was saved, unless `force`).
    func load(force: Bool = false) {
        guard !isDemo else { return }
        showing = .browse; total = 0; profile = nil; choosingFor = nil
        let mode = prefs.discoverMode, category = DiscoverCatalog.find(prefs.discoverCategory)
        if mode == .starred { run("Loading…") { try await $0.fillStars() }; return }
        run("Loading…") { m in
            let (candidates, fetched) = try await m.service.candidates(mode, category, force: force)
            let key = DiscoverService.key(mode, category.key)
            let baseline = await m.service.baseline(key, week: m.prefs.discoverCompareWeek)
            await m.meter.update(from: m.client)
            try Task.checkCancellation()
            m.baseline = baseline
            m.ordered = DiscoverService.order(candidates, mode: mode, baseline: baseline)
            m.filtering = m.checksMac && mode != .featured
            try await m.fill(m.firstBatch)
            if mode == .featured && m.hasToken && !m.prefs.discoverLight && !m.meter.isTight { try await m.markMacBuilds() }
            await m.service.record(key, m.items)
            try Task.checkCancellation()
            m.startPrefetch(category, mode, hasToken: m.hasToken)
            var parts = ["updated " + fetched.friendlyAgo]
            if let b = baseline { parts.append("movement vs " + (b.age / 3600 < 30 ? "yesterday" : b.days >= 6 ? "last week" : "\(Int(b.days.rounded())) days ago")) }
            else if mode != .featured { parts.append("movement arrows appear on your next visit: today's ranking is saved") }
            m.status = "\(m.items.count) shown  ·  " + parts.joined(separator: "  ·  ") + (m.meter.isTight && m.prefs.discoverMacOnly && m.hasToken ? "  ·  Mac check paused to save your requests" : "")
            if m.items.isEmpty && !m.canLoadMore {
                m.notice = m.filtering ? "Nothing here has Mac downloads right now. Try another tab or category, or turn off “Only projects with Mac downloads”." : "Nothing matched here right now. Try another tab or category."
            }
        }
    }

    func loadMore() {
        guard !isBusy, canLoadMore, !isDemo else { return }
        switch showing {
        case .browse:
            let before = status
            let starred = prefs.discoverMode == .starred
            run(before, clear: false) { m in
                try await m.fill(starred && !m.filtering ? 100 : m.firstBatch)
                let rest = before.range(of: "  ·  ").map { String(before[$0.upperBound...]) }
                m.status = starred ? before : "\(m.items.count) shown" + (rest.map { "  ·  " + $0 } ?? "")
            }
        case .search(let text): page += 1; run("", clear: false) { try await $0.fillSearch(text) }
        case .owner(let login): page += 1; run("", clear: false) { try await $0.fillOwner(login) }
        }
    }

    // MARK: searching

    /// Shows what GitHub finds for `text` on the Discover page. With an app from this Mac, the person is picking which project it comes from.
    func search(_ text: String, for app: ScannedApp? = nil) {
        guard !isDemo else { return }
        prefetchTask?.cancel(); prefetchTag = nil          // the person's own search goes first
        showing = .search(text); total = 0; profile = nil; choosingFor = app
        showPage()
        run("Searching…") { try await $0.fillSearch(text) }
    }

    func setSearchSort(_ sort: SearchSort) {
        guard sort != searchSort, case .search(let text) = showing else { return }
        searchSort = sort
        guard !isDemo else { return }
        run("Searching…") { try await $0.fillSearch(text) }
    }

    private func fillSearch(_ text: String) async throws {
        let sort = searchSort.key ?? (text.contains(":") ? "stars" : nil)        // "topic:emulator" has no best match, so the most starred come first
        let found: (items: [RepoInfo], total: Int)
        do { found = try await client.searchPage(text, sort: sort, page: page) }
        catch { if page > 1, !Task.isCancelled { page -= 1; canLoadMore = true }; throw error }
        try Task.checkCancellation()
        append(found.items)
        total = found.total; status = ""
        canLoadMore = !found.items.isEmpty && items.count < min(total, 240)
        if items.isEmpty { notice = "Nothing was found for “\(text)”. Try fewer or different words, or paste a link to the project." }
    }

    /// Everything from one developer, the most recently worked on first.
    func showOwner(source: String, login: String) {
        guard source == "github" else { say("Developer pages are only available for GitHub projects.", .info); return }
        guard !isDemo else { say("This is a demo, so nothing is looked up.", .info); return }
        prefetchTask?.cancel(); prefetchTag = nil
        let app = choosingFor
        showing = .owner(login); total = 0; profile = nil; choosingFor = app
        showPage()
        run("Loading \(login)'s projects…") { m in
            do {
                let user = try await m.client.user(login)
                try Task.checkCancellation()
                m.profile = user
            } catch let e as SourceError where !e.rateLimited {}          // the projects can still be shown
            try await m.fillOwner(login)
        }
    }

    private func fillOwner(_ login: String) async throws {
        let found: [RepoInfo]
        do { found = try await client.ownerRepos(login, page: page) }
        catch { if page > 1, !Task.isCancelled { page -= 1; canLoadMore = true }; throw error }
        try Task.checkCancellation()
        append(found.filter { !$0.fork })
        canLoadMore = found.count >= 30; status = ""
        if items.isEmpty && !canLoadMore { notice = "\(login) has no public projects to show." }
    }

    private func append(_ repos: [RepoInfo]) {
        var seen = Set(items.map(\.id))
        for i in repos.map(DiscoverItem.init) where seen.insert(i.id).inserted { items.append(i) }       // results can shift between pages
    }

    /// Leaves a search or a developer's page.
    func backToBrowse() {
        guard showing != .browse else { return }
        if isDemo { showing = .browse; total = 0; profile = nil; choosingFor = nil } else { load() }
    }

    // MARK: your stars

    /// Goes straight to the Your stars tab (from an empty library).
    func openStars() { prefs.discoverMode = .starred; showPage(); if isDemo { showing = .browse } else { load() } }

    /// Reads everything the person has starred (their stars are public, so no token is needed), then shows it.
    func syncStars() {
        guard !isDemo else { say("This is a demo, so nothing is looked up.", .info); return }
        if isBlankText(prefs.starsUser) { prefs.starsUser = prefs.gitHubLogin }          // signed in: no need to type it
        guard let user = StarsStore.cleanUser(prefs.starsUser) else { say(prefs.starsUser.isEmpty ? "Type your GitHub username first" : "That doesn't look like a GitHub username", .warn); return }
        prefs.starsUser = user
        run("Reading \(user)'s stars…") { m in
            let mine = m.generation
            let n = try await m.stars.sync(user) { [weak m] n in Task { @MainActor in if let m, m.generation == mine, m.isBusy { m.status = "Reading \(user)'s stars… \(n) so far" } } }
            try Task.checkCancellation()
            if n == 0 { m.say("\(user) hasn't starred anything yet", .info) }
            else { m.say("Synced \(n) starred project\(n == 1 ? "" : "s")", .success); m.note("Synced \(n) starred project\(n == 1 ? "" : "s") from GitHub (\(user))") }
            try await m.fillStars()
        }
    }

    /// Follows what is typed in the stars filter, a moment after the typing stops.
    func setStarsQuery(_ text: String) {
        guard text != starsQuery else { return }
        starsQuery = text
        guard !isDemo, showing == .browse, prefs.discoverMode == .starred else { return }
        let pause = typingPause
        run(status, clear: false) { m in try await Task.sleep(for: pause); m.items = []; try await m.fillStars() }       // what is on screen stays until the typing stops
    }

    private func fillStars() async throws {
        let saved = await stars.stars()
        await meter.update(from: client)
        try Task.checkCancellation()
        if prefs.starsUser.isEmpty { prefs.starsUser = saved.user.isEmpty ? prefs.gitHubLogin : saved.user }
        hasStars = !saved.items.isEmpty; baseline = nil
        guard !saved.items.isEmpty else {
            status = ""
            notice = saved.user.isEmpty && !prefs.starsUser.isEmpty ? "Press “Sync stars” to bring in everything you've starred." : saved.user.isEmpty ? "Enter your GitHub username and press “Sync stars” to bring in everything you've starred." : "No starred projects found for that account."
            return
        }
        let matching = StarsStore.filter(saved.items, starsQuery)
        ordered = matching.map(\.repo); next = 0
        starredAt = Dictionary(matching.compactMap { s in s.at.map { (s.repo.fullName, $0) } }, uniquingKeysWith: { a, _ in a })
        filtering = checksMac
        try await fill(filtering ? firstBatch : 100)
        status = (matching.count == saved.items.count ? "" : "\(matching.count) of ") + "\(saved.items.count) stars  ·  synced \(saved.synced.friendlyAgo) from \(saved.user)"
        if items.isEmpty && !canLoadMore {
            notice = filtering && !matching.isEmpty ? "None of these have Mac downloads yet. Turn off “Only projects with Mac downloads” to see them all." : "Nothing matches that filter."
        }
    }

    // MARK: filling the list

    /// Adds the next batch of the list, skipping projects with nothing for the Mac when that filter is on.
    private func fill(_ want: Int) async throws {
        var added = 0
        func add(_ repo: RepoInfo, mac: Bool?) {
            var item = DiscoverService.annotate(repo, rank: items.count + 1, baseline: baseline)
            item.hasMacBuild = mac; item.starredAt = starredAt[repo.fullName]
            items.append(item); added += 1
        }
        if !filtering {
            while next < ordered.count && added < want { add(ordered[next], mac: nil); next += 1 }
        } else {
            var checkedCount = 0
            let limit = prefs.discoverLight ? 40 : 100
            while next < ordered.count && added < want && checkedCount < limit {
                try Task.checkCancellation()
                let batchStart = next
                let batch = Array(ordered[next..<min(next + 14, ordered.count)])
                next += batch.count; checkedCount += batch.count
                status = "Checking which projects have Mac downloads… \(items.count) found"
                let service = self.service
                let verdicts = await withTaskGroup(of: (Int, Bool?).self) { group -> [Bool?] in
                    for (i, repo) in batch.enumerated() { group.addTask { (i, try? await service.hasMacBuild(repo)) } }       // rate-limited or unreachable: keep it rather than hide it
                    var out = [Bool?](repeating: nil, count: batch.count)
                    for await (i, v) in group { out[i] = v }
                    return out
                }
                try Task.checkCancellation()
                for k in batch.indices {
                    if added >= want { next = batchStart + k; break }      // enough for now: the rest stay for "Load more"
                    if verdicts[k] == false { continue }
                    add(batch[k], mac: verdicts[k])
                }
            }
            await service.saveMacChecks()
        }
        canLoadMore = next < ordered.count
    }

    /// For hand-picked projects, which are always shown, adds a "Mac" badge to the ones confirmed to have Mac downloads.
    private func markMacBuilds() async throws {
        for i in items.indices {
            try Task.checkCancellation()
            guard let mac = try? await service.hasMacBuild(items[i].repo) else { return }       // allowance used up: stop quietly
            try Task.checkCancellation()
            items[i].hasMacBuild = mac
        }
        await service.saveMacChecks()
    }

    func setMode(_ m: DiscoverMode) { guard m != prefs.discoverMode else { return }; starredAt = [:]; prefs.discoverMode = m; load() }
    func setCategory(_ c: String) { guard c != prefs.discoverCategory else { return }; prefetchTask?.cancel(); prefs.discoverCategory = c; load() }
    func setCompare(week: Bool) { guard week != prefs.discoverCompareWeek else { return }; prefs.discoverCompareWeek = week; load() }
    func setMacOnly(_ on: Bool) { prefs.discoverMacOnly = on; load() }
    func setLight(_ on: Bool) {
        prefs.discoverLight = on
        if on { prefetchTask?.cancel(); prefetchTag = nil }          // stop preparing the other tabs right away
        if !isDemo, showing == .browse, !items.isEmpty { load() }
    }

    func useLightMode() { setLight(true); say("Light mode is on. Discover will use far fewer requests.", .success) }

    /// The same list again, after something went wrong.
    func tryAgain() {
        switch showing {
        case .browse: load(force: prefs.discoverMode != .starred)
        case .search(let text): search(text, for: choosingFor)
        case .owner(let login): showOwner(source: "github", login: login)
        }
    }

    /// Full mode only, with a token and plenty of allowance left (at least 1,500): quietly prepares the other tabs of this category
    /// (their lists, and which projects have Mac downloads) while the person looks at this one, so switching tabs is instant.
    /// It waits for the person's own searches to finish first, and stops as soon as the allowance runs low.
    private func startPrefetch(_ category: DiscoverCategory, _ current: DiscoverMode, hasToken: Bool) {
        let remaining = meter.status.remaining
        guard !isDemo, hasToken, current != .featured, current != .starred, !prefs.discoverLight, !(remaining >= 0 && remaining < 1500) else { return }
        let verify = prefs.discoverMacOnly, week = prefs.discoverCompareWeek
        let tag = "\(category.key)|\(verify)|\(week)"
        if prefetchTag == tag, prefetchTask?.isCancelled == false { return }          // already preparing this category
        prefetchTask?.cancel()
        prefetchTag = tag
        let service = self.service, client = self.client, pause = prefetchPause
        prefetchTask = Task.detached(priority: .utility) { [weak self] in
            for m in [DiscoverMode.trending, .popular, .new, .updated] where m != current {
                var waited = 0
                while waited < 60 && !Task.isCancelled {
                    if await service.canPrefetch() { break }
                    waited += 1; try? await Task.sleep(for: pause)
                }      // the person's own searches go first
                let roomLeft = await service.canPrefetch()
                if Task.isCancelled || !roomLeft { return }
                guard let (items, _) = try? await service.candidates(m, category, force: false) else { continue }
                if verify {
                    let baseline = await service.baseline(DiscoverService.key(m, category.key), week: week)
                    let ordered = DiscoverService.order(items, mode: m, baseline: baseline)
                    await service.preverify(Array(ordered.prefix(48)))
                }
            }
            await self?.prefetchFinished(client)
        }
    }

    private func prefetchFinished(_ client: SourceClient) async { await meter.update(from: client) }

    func stopPrefetch() { prefetchTask?.cancel(); prefetchTag = nil }

    /// Waits for the tabs being prepared in the background (used by tests).
    func waitForPrefetch() async { await prefetchTask?.value }
    /// Waits for the list that is being built (used by tests).
    func waitUntilIdle() async { await task?.value }

    /// A token was saved or removed since the last list: what is said about it has to follow, and a list that was cut short can be loaded now.
    func refreshToken() async {
        guard !isDemo, !isBusy else { return }
        await prepare()
        let now = await client.hasToken
        guard now != hasToken else { return }
        hasToken = now
        if now, limitReached { tryAgain() }
    }

    func appeared() { if showing == .browse && items.isEmpty && !isBusy && error == nil && notice == nil && !isDemo { load() } }
}
