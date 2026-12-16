import AppKit
import Foundation
import Observation
import ReleaseSyncKit

/// Looking through the apps on this Mac and working out which ones come from projects ReleaseSync can follow (the Windows "Scan this PC").
/// Reading the apps asks no website: their own files, a list of well-known apps and Homebrew's saved data name most of the projects. GitHub is
/// searched only when the person asks, and what it finds is a guess until they say it is right. Adding never installs anything: the copy that is
/// already here is the one that gets tracked.
@MainActor
@Observable
final class ScanModel {
    /// How an app came to be linked to a project.
    enum Kind: Equatable {
        case app, known, homebrew, library, person
        /// Only a guess; the person has to say whether it is right.
        case likely, possible
        var isGuess: Bool { self == .likely || self == .possible }
        var text: String {
            switch self {
            case .app: "Linked by the app"
            case .known: "Well-known app"
            case .homebrew: "Linked by Homebrew"
            case .library: "Same as in your library"
            case .person: "Linked by you"
            case .likely: "Likely match"
            case .possible: "Possible match"
            }
        }
    }

    struct Row: Identifiable, Equatable {
        var id: String { app.path }
        var app: ScannedApp
        var kind: Kind?
        var ref: RepoRef?
        /// What the project's page says, once it has been asked.
        var info: RepoInfo?
        /// The project's releases, newest first; nil until they have been looked at.
        var releases: [ReleaseInfo]?
        /// Other search results that could be it, for when the first one isn't.
        var others: [AppMatcher.Guess] = []
        var selected = false
        var busy = false
        /// GitHub has been searched for it already.
        var searched = false
        var note: String?

        var isGuess: Bool { kind?.isGuess ?? false }
        var latest: String? { (releases?.first { !$0.prerelease } ?? releases?.first)?.tag }
    }

    enum Work: Equatable { case scanning, lookingUp, adding }
    enum Filter: String, CaseIterable { case all = "All", linked = "Linked", guesses = "To confirm", inLibrary = "In your library", other = "Other apps" }

    private(set) var rows: [Row] = []
    private(set) var work: Work?
    private(set) var status = ""
    private(set) var progress: (done: Int, total: Int)?
    private(set) var lastScan: Date?
    // what the page is showing, kept here so it survives a visit to another page
    var filter = Filter.all
    var query = ""

    private let folders: [URL]
    private let casks: [URL]?
    private var running: Task<Void, Never>?
    private var hasToken = false
    private var isDemo = false
    private var library: LibraryModel!
    private var install: InstallModel!
    private var prefs: ViewPrefs!
    private var toasts: Toasts!
    private var log: ActivityLog!

    /// `folders` and `casks` replace the usual places (for tests).
    init(folders: [URL]? = nil, casks: [URL]? = nil) {
        self.folders = folders ?? Self.standardFolders
        self.casks = casks ?? (folders == nil ? nil : [])
    }

    /// Made-up rows for the demo.
    init(showing rows: [Row]) { folders = []; casks = []; self.rows = rows; lastScan = Date(); isDemo = true; status = "Done. This is made-up data." }

    /// Gives the model what it works with (called once, when the app's models are put together).
    func connect(library: LibraryModel, install: InstallModel, prefs: ViewPrefs, toasts: Toasts, log: ActivityLog) {
        self.library = library; self.install = install; self.prefs = prefs; self.toasts = toasts; self.log = log
    }

    var isWorking: Bool { work != nil }
    func cancel() { running?.cancel() }

    /// Runs something that Cancel can stop, and that goes on when the person leaves the page.
    private func run(_ kind: Work, _ body: @escaping @MainActor () async -> Void) async {
        guard work == nil else { return }
        if isDemo { toasts.show("This is a demo, so nothing is looked up or added.", .info); return }
        work = kind
        let task = Task { await body() }
        running = task
        await task.value
        work = nil; progress = nil; running = nil
    }

    private func change(_ id: String, _ edit: (inout Row) -> Void) {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        edit(&rows[i])
    }

    // MARK: what the person decided before (kept on this Mac, by the app's identifier)

    private static func decisionKey(_ app: ScannedApp) -> String { app.bundleId ?? app.path }
    private func dismissed(_ app: ScannedApp) -> Set<String> { Set(prefs.scanDismissed[Self.decisionKey(app)] ?? []) }
    private func decided(_ app: ScannedApp) -> RepoRef? {
        // "github owner/repo", "forgejo:git.example.test owner/repo"
        guard let parts = prefs.scanLinks[Self.decisionKey(app)]?.split(separator: " ", maxSplits: 1), parts.count == 2, let slash = parts[1].lastIndex(of: "/") else { return nil }
        return RepoRef(source: String(parts[0]), owner: String(parts[1][..<slash]), repo: String(parts[1][parts[1].index(after: slash)...]))
    }
    private func remember(_ ref: RepoRef, for app: ScannedApp) {
        prefs.scanLinks[Self.decisionKey(app)] = "\(ref.source) \(ref.owner)/\(ref.repo)"
        prefs.scanDismissed[Self.decisionKey(app)]?.removeAll { $0 == ref.key }
    }

    // MARK: scanning

    /// Reads the apps on this Mac and links the ones that say where they come from.
    func scan() async {
        await run(.scanning) { [self] in
            status = "Reading the apps in your Applications folders…"
            let found = await installedApps()
            if Task.isCancelled { status = "Scan cancelled."; return }
            let before = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            rows = found.map { app in
                var row = linked(Row(app: app))
                // what was fetched or found in an earlier scan is still good
                if let old = before[row.id] {
                    if old.ref == row.ref || (row.ref == nil && old.isGuess) { let app = row.app; row = old; row.app = app; row.busy = false }
                    else if row.ref == nil { row.searched = old.searched; row.note = old.note }
                }
                return row
            }
            .sorted { $0.app.name.localizedCaseInsensitiveCompare($1.app.name) == .orderedAscending }
            lastScan = Date()
            selectAll(true)
            hasToken = await library.hasSecret(SecretTarget.gitHubToken)
            let stopped = await checkLinked()
            let n = rows.filter { $0.ref != nil && !$0.isGuess }.count
            log.add("Scanned this Mac: \(n) linked to a project", .info)
            if let stopped { status = stopped }
            else { status = Task.isCancelled ? "Stopped. \(n) app\(n == 1 ? "" : "s") linked to a project." : "Done. \(n) app\(n == 1 ? "" : "s") linked to a project, \(rows.count - n) others." }
        }
    }

    /// Links a row to the project its app comes from, as far as that can be told without asking anyone.
    private func linked(_ row: Row) -> Row {
        var row = row
        let app = row.app, no = dismissed(app)
        row.kind = nil; row.ref = nil; row.info = nil; row.releases = nil
        if let ref = decided(app) { row.ref = ref; row.kind = .person; return row }
        switch AppMatcher.match(app, library: library.apps.map { ($0.key, $0.repo, $0.displayName) }, except: no) {
        case .library(let key)?:
            guard let a = library.apps.first(where: { $0.key == key }) else { break }
            row.ref = RepoRef(source: a.source, owner: a.owner, repo: a.repo); row.kind = .library
        case .feed(let ref)?:
            row.ref = ref
            row.kind = switch AppMatcher.project(of: app, except: no)?.origin { case .known?: .known; case .homebrew?: .homebrew; default: .app }
        case nil:
            if let guess = app.homebrewGuess, !no.contains(guess.key) { row.ref = guess; row.kind = .possible }
        }
        return row
    }

    /// Asks for the latest release of the linked apps, as the Windows scan does. Without a token GitHub allows about 60 requests an hour, so then
    /// only a short list is looked at now; the rest is looked at when it is added. Returns why it stopped early, if it did.
    private func checkLinked() async -> String? {
        let todo = rows.filter { $0.ref != nil && !$0.isGuess && $0.releases == nil && !isInLibrary($0) }.map(\.id)
        guard !todo.isEmpty, hasToken || todo.count <= 8 else { return nil }
        for (i, id) in todo.enumerated() {
            if Task.isCancelled { return nil }
            status = "Checking \(todo.count) linked app\(todo.count == 1 ? "" : "s")…"; progress = (i, todo.count)
            if let error = await fetch(id, page: hasToken), error.rateLimited { return error.message }
            let rate = await library.sourceClient.rate
            if rate.remaining >= 0, rate.remaining < (hasToken ? ReleaseStore.reserve : 10) { return "GitHub's allowance for requests is nearly used up, so the latest versions of the others weren't looked at. You can still add them." }
        }
        return nil
    }

    /// Reads a linked project's releases (and its page, when asked to). A project that isn't there any more is unlinked again.
    @discardableResult
    private func fetch(_ id: String, page: Bool) async -> SourceError? {
        guard var ref = rows.first(where: { $0.id == id })?.ref else { return nil }
        change(id) { $0.busy = true }
        defer { change(id) { $0.busy = false } }
        await library.prepareClient()
        let client = library.sourceClient
        do {
            ref = try await Self.identify(ref, client)
            var info: RepoInfo?
            if page {
                let i = try await client.repo(source: ref.source, owner: ref.owner, repo: ref.repo)
                info = i; ref = RepoRef(source: ref.source, owner: i.ownerLogin.isEmpty ? ref.owner : i.ownerLogin, repo: i.name.isEmpty ? ref.repo : i.name)
            }
            let releases = try await client.releases(source: ref.source, owner: ref.owner, repo: ref.repo, etag: nil).releases
            change(id) { $0.ref = ref; $0.releases = releases; if let info { $0.info = info } }
            await library.meter.update(from: client)
            return nil
        } catch {
            await library.meter.update(from: client)
            let problem = error as? SourceError ?? SourceError(error.localizedDescription)
            if problem.status == 404 { change(id) { $0.ref = nil; $0.kind = nil; $0.info = nil; $0.selected = false; $0.note = "The project page it points to couldn't be read" } }
            return problem
        }
    }

    /// A link to some other site can be a Forgejo (Gitea) or a GitLab site; asking for the project tells which.
    private static func identify(_ ref: RepoRef, _ client: SourceClient) async throws -> RepoRef {
        guard ref.source.hasPrefix("unknown:") else { return ref }
        let host = ref.source.dropFirst("unknown:".count), path = (ref.fullPath ?? "\(ref.owner)/\(ref.repo)").split(separator: "/").map(String.init)
        if (try? await client.repo(source: "forgejo:" + host, owner: ref.owner, repo: ref.repo)) != nil { return RepoRef(source: "forgejo:" + host, owner: ref.owner, repo: ref.repo) }
        let nested = RepoRef(source: "gitlab:" + host, owner: path.dropLast().joined(separator: "/"), repo: path.last ?? ref.repo)
        if (try? await client.repo(source: nested.source, owner: nested.owner, repo: nested.repo)) != nil { return nested }
        throw SourceError("Couldn't find a project at \(host)/\(ref.owner)/\(ref.repo). Check the address.")
    }

    // MARK: what a row means

    func isInLibrary(_ row: Row) -> Bool { row.ref.map { r in library.apps.contains { $0.key == r.key } } ?? false }
    /// Already in the library, with a copy on this Mac that ReleaseSync keeps an eye on: nothing left to do.
    func isTracked(_ row: Row) -> Bool { !row.isGuess && isInLibrary(row) && install.records[row.ref!.key] != nil }
    func canSelect(_ row: Row) -> Bool { row.ref != nil && !row.isGuess && !isTracked(row) }

    func statusText(_ row: Row) -> (text: String, update: Bool) {
        if isTracked(row) { return ("Already in your library", false) }
        guard let key = row.ref?.key else { return (row.note ?? "", false) }
        if row.busy { return ("Checking releases…", false) }
        let mine = isInLibrary(row)
        guard let latest = row.latest ?? (mine ? library.releases[key]?.latestTag : nil) else {
            if mine { return ("In your library, this copy isn't tracked yet", false) }
            return (row.releases == nil ? "" : "No releases published", false)
        }
        guard let have = row.app.version else { return ("Latest release \(latest)", false) }
        return VersionUtil.isNewer(latest, than: have) ? ("Update available: \(have) → \(latest)", true) : ("Up to date (\(latest))", false)
    }

    /// The rows the page shows, in its three parts, after the search box and the filter; and how many there are of each kind.
    var sections: (linked: [Row], guesses: [Row], other: [Row], counts: [Filter: Int]) {
        let words = query.trimmingCharacters(in: .whitespaces)
        let hits = words.isEmpty ? rows : rows.filter { r in [r.app.name, r.ref.map { "\($0.owner)/\($0.repo)" }, r.info?.description].contains { $0?.localizedCaseInsensitiveContains(words) ?? false } }
        let guesses = hits.filter(\.isGuess), sure = hits.filter { $0.ref != nil && !$0.isGuess }
        let mine = sure.filter(isTracked), new = sure.filter { !isTracked($0) }
        let other = hits.filter { $0.ref == nil && !(prefs.scanHideUnlikely && AppMatcher.isUnlikely($0.app)) }
        let counts: [Filter: Int] = [.all: sure.count + guesses.count + other.count, .linked: new.count, .guesses: guesses.count, .inLibrary: mine.count, .other: other.count]
        switch filter {
        case .all: return (new + mine, guesses, other, counts)
        case .linked: return (new, [], [], counts)
        case .guesses: return ([], guesses, [], counts)
        case .inLibrary: return (mine, [], [], counts)
        case .other: return ([], [], other, counts)
        }
    }

    // MARK: choosing

    var selectedCount: Int { rows.filter { $0.selected && canSelect($0) }.count }
    func select(_ id: String, _ on: Bool) { change(id) { $0.selected = on } }

    /// Ticks or unticks the linked apps. A second copy of the same app and a copy from the App Store (which updates itself) are left for the person to tick.
    func selectAll(_ on: Bool) {
        var seen = Set<String>()
        for i in rows.indices where canSelect(rows[i]) { rows[i].selected = on && !rows[i].app.fromAppStore && seen.insert(rows[i].ref!.key).inserted }
    }

    // MARK: looking up on GitHub

    private var toLookUp: [Row] { sectionsOther.filter { !$0.searched } }
    private var sectionsOther: [Row] { rows.filter { $0.ref == nil && !(prefs.scanHideUnlikely && AppMatcher.isUnlikely($0.app)) } }
    var canLookUpAll: Bool { work == nil && !toLookUp.isEmpty }

    /// GitHub allows about 10 searches a minute without a token and 30 with one; the first few go out at once.
    var lookUpAllText: String {
        let n = Double(toLookUp.count), secs = Int((n + max(0, hasToken ? (n - 16) / 0.45 : (n - 6) / 0.15)).rounded(.up))
        return secs >= 90 ? "Find all on GitHub (~\((secs + 30) / 60) min)" : "Find all on GitHub (~\(secs) s)"
    }

    /// Searches GitHub for one app by name. What it finds is shown as a guess. Returns false when GitHub's limit was reached.
    @discardableResult
    private func search(for id: String) async -> Bool {
        guard let row = rows.first(where: { $0.id == id }), row.ref == nil, !row.busy else { return true }
        let words = AppMatcher.cleanName(row.app.name)
        guard words.count >= 2 else { change(id) { $0.note = "Name too short to search for"; $0.searched = true }; return true }
        change(id) { $0.busy = true; $0.note = nil }
        defer { change(id) { $0.busy = false } }
        await library.prepareClient()
        do {
            let found = try await library.sourceClient.search("\(words) in:name fork:false", sort: "stars", perPage: 20)
            let guesses = AppMatcher.guesses(for: row.app, from: found, except: dismissed(row.app))
            change(id) { $0.searched = true; $0.note = guesses.isEmpty ? "No match found on GitHub" : nil; Self.offer(guesses, to: &$0) }
        } catch {
            if Task.isCancelled || error is CancellationError { return true }
            let limit = [403, 429].contains((error as? SourceError)?.status ?? 0)
            change(id) { $0.note = limit ? "GitHub's search limit was reached. Try again in a minute" : error.localizedDescription }
            return !limit
        }
        return true
    }

    private static func offer(_ guesses: [AppMatcher.Guess], to row: inout Row) {
        row.releases = nil; row.selected = false
        row.info = guesses.first?.info
        row.ref = guesses.first.map { RepoRef(source: $0.info.source, owner: $0.info.ownerLogin, repo: $0.info.name) }
        row.kind = guesses.first.map { $0.likely ? .likely : .possible }
        row.others = Array(guesses.dropFirst())
    }

    func lookUp(_ id: String) async {
        if isDemo { toasts.show("This is a demo, so nothing is looked up or added.", .info); return }
        if await search(for: id) == false { toasts.show("GitHub's search limit was reached. Try again in a minute.", .warn) }
    }

    func lookUpAll() async {
        await run(.lookingUp) { [self] in
            let todo = toLookUp.map { (id: $0.id, name: $0.app.name) }
            var done = 0, limited = false
            for app in todo {
                if Task.isCancelled { break }
                status = "Looking for “\(app.name)” on GitHub…  \(done + 1)/\(todo.count)"; progress = (done, todo.count)
                if await search(for: app.id) == false { limited = true; break }
                done += 1
            }
            let hits = rows.filter { r in r.isGuess && todo.contains { $0.id == r.id } }.count
            if limited { status = "GitHub's search limit was reached after \(done) look-ups. \(hits) possible match\(hits == 1 ? "" : "es") found; try the rest again in a minute." }
            else if Task.isCancelled { status = "Stopped after \(done) look-ups. \(hits) possible match\(hits == 1 ? "" : "es") found." }
            else { status = "Finished looking up \(done) app\(done == 1 ? "" : "s"). \(hits) possible match\(hits == 1 ? "" : "es") found\(hits == 0 ? "" : " to confirm")." }
        }
    }

    // MARK: the person's word on it

    /// "This is it": the guess is right.
    func confirm(_ id: String) async {
        guard let row = rows.first(where: { $0.id == id }), row.isGuess, let ref = row.ref else { return }
        if isDemo { toasts.show("This is a demo, so nothing is looked up or added.", .info); return }
        remember(ref, for: row.app)
        change(id) { $0.kind = .person; $0.others = []; $0.selected = true }
        if !isInLibrary(row) { await fetch(id, page: row.info == nil) }
    }

    /// "Not this one": it isn't suggested for this app again; the next best guess takes its place, if there is one.
    func dismiss(_ id: String) {
        guard let row = rows.first(where: { $0.id == id }), let ref = row.ref else { return }
        if isDemo { toasts.show("This is a demo, so nothing is looked up or added.", .info); return }
        let key = Self.decisionKey(row.app)
        prefs.scanLinks[key] = nil
        prefs.scanDismissed[key] = (prefs.scanDismissed[key] ?? []) + [ref.key]
        change(id) { r in
            let next = r.others
            r = linked(r); r.others = []; r.selected = false; r.note = nil
            if r.ref == nil { Self.offer(next, to: &r); if r.ref == nil { r.note = "Not linked" } }
        }
    }

    /// Links an app to the project the person typed the address of. Returns what was wrong with it, in plain words, or nil.
    func link(_ id: String, to address: String) async -> String? {
        guard let ref = RepoRef.parse(address) else { return "That doesn't look like a repository address." }
        return await link(id, to: ref)
    }

    func link(_ id: String, to ref: RepoRef) async -> String? {
        if isDemo { return "This is a demo, so nothing is linked." }
        guard let row = rows.first(where: { $0.id == id }) else { return nil }
        change(id) { $0.ref = ref; $0.kind = .person; $0.info = nil; $0.releases = nil; $0.others = []; $0.note = nil }
        if let problem = await fetch(id, page: true) { change(id) { $0 = row }; return problem.message }
        guard let now = rows.first(where: { $0.id == id })?.ref else { return nil }
        remember(now, for: row.app)
        change(id) { $0.selected = true }
        toasts.show("Linked \(row.app.name) to \(now.owner)/\(now.repo)", .success)
        return nil
    }

    /// Projects to choose from when linking by hand, most starred first.
    func find(_ words: String) async -> Result<[RepoInfo], SourceError> {
        if isDemo { return .success([]) }
        await library.prepareClient()
        do { return .success(try await library.sourceClient.search(words + " archived:false", sort: "stars", perPage: 20)) }
        catch { return .failure(error as? SourceError ?? SourceError(error.localizedDescription)) }
    }

    // MARK: adding

    /// Puts the ticked apps in the library and starts tracking the copies that are here. Nothing is downloaded or installed.
    /// Returns how many of them have an update waiting.
    @discardableResult
    func addSelected() async -> Int {
        var updates = 0
        await run(.adding) { [self] in
            var keys = Set<String>()
            let picks = rows.filter { $0.selected && canSelect($0) && keys.insert($0.ref!.key).inserted }
            guard !picks.isEmpty else { return }
            status = "Adding \(picks.count) app\(picks.count == 1 ? "" : "s")…"; progress = (0, picks.count)
            // a site nobody has looked at yet has to be identified before it can be in the library
            for row in picks where row.ref!.source.hasPrefix("unknown:") { await fetch(row.id, page: false) }
            let ready = picks.compactMap { p in rows.first { $0.id == p.id } }.filter { $0.ref != nil && !$0.ref!.source.hasPrefix("unknown:") }
            let pre = prefs.defaultPrereleases
            let problem = await library.edit { doc, now in
                var changed = false
                for row in ready { if LibraryEdits.addApp(source: row.ref!.source, owner: row.ref!.owner, repo: row.ref!.repo, includePrereleases: pre, in: &doc, now: now) { changed = true } }
                return changed
            }
            if let problem { status = problem; toasts.show(problem, .error); return }

            var added = 0, limited = false
            for row in ready {
                let key = row.ref!.key
                guard let app = library.apps.first(where: { $0.key == key }) else { continue }
                progress = (added, ready.count)
                // out of requests, or told to stop: what's here is tracked all the same, and the next check fills in the latest versions
                if library.releases[key]?.lastChecked == nil, !Task.isCancelled, !(limited && app.source == "github") {
                    status = "Getting the latest version of \(row.app.name)…  \(added + 1)/\(ready.count)"
                    await library.checkApp(key)
                    let left = await library.sourceClient.rate.remaining
                    if left == 0 { limited = true }
                }
                await install.adopt(row.app, as: app, info: library.releases[key].flatMap { $0.releases.isEmpty ? nil : $0 } ?? Self.known(row), quiet: true)
                change(row.id) { $0.selected = false }
                added += 1
                if install.facts(app, library.releases[key]).hasUpdate { updates += 1 }
            }
            guard added > 0 else { status = "Nothing was added. \(rows.first { r in picks.contains { $0.id == r.id } && r.note != nil }?.note ?? "")"; return }
            let what = "Added \(added) app\(added == 1 ? "" : "s")"
            status = what + "."
            log.add(what + " from the Mac scan", .success)
            toasts.show(limited ? what + ". GitHub's hourly allowance is used up, so some latest versions show up later" : (updates > 0 ? "\(what). \(updates) \(updates == 1 ? "has" : "have") an update waiting" : "\(what). You're up to date"), limited ? .warn : .success)
        }
        return updates
    }

    /// The releases seen during the scan, for matching the installed version when they couldn't be fetched again.
    private static func known(_ row: Row) -> AppRelease? {
        guard let releases = row.releases, !releases.isEmpty else { return nil }
        var info = AppRelease()
        info.releases = releases.map { var s = ReleaseSummary(); s.tag = $0.tag; s.published = $0.publishedAt; s.prerelease = $0.prerelease; return s }
        return info
    }

    // MARK: extra folders

    /// Returns false when it is looked in already.
    func addFolder(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        guard !prefs.scanFolders.contains(path), !folders.contains(where: { $0.path == path }) else { return false }
        prefs.scanFolders.append(path)
        return true
    }

    func removeFolder(_ path: String) { prefs.scanFolders.removeAll { $0 == path } }

    // MARK: reading the apps

    /// The copies on this Mac of the given library apps (keys), by key. Importing a list uses this to track what is here instead of installing it again.
    func copies(of keys: Set<String>) async -> [String: ScannedApp] {
        let wanted = library.apps.filter { keys.contains($0.key) }.map { (key: $0.key, repo: $0.repo, displayName: $0.displayName) }
        var out: [String: ScannedApp] = [:]
        for app in await installedApps() {
            let key: String?
            if let mine = decided(app) { key = mine.key }
            else if case .library(let k)? = AppMatcher.match(app, library: wanted, except: dismissed(app)) { key = k }
            else { key = nil }
            if let key, keys.contains(key), out[key] == nil { out[key] = app }
        }
        return out
    }

    /// Every app in the usual folders and the person's own, with what Homebrew knows about them.
    func installedApps() async -> [ScannedApp] {
        let folders = self.folders + prefs.scanFolders.map { URL(fileURLWithPath: $0, isDirectory: true) }, casks = self.casks
        return await Task.detached(priority: .userInitiated) {
            var apps = Self.findApps(in: folders)
            for file in casks ?? Self.homebrewLists() { if let data = Self.readFile(file, max: 80_000_000) { autoreleasepool { HomebrewCasks.annotate(&apps, with: data) } } }
            return apps
        }.value
    }

    nonisolated static var standardFolders: [URL] { [URL(fileURLWithPath: "/Applications"), FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")] }

    /// The lists of apps that Homebrew keeps in its cache (nothing without Homebrew).
    nonisolated private static func homebrewLists() -> [URL] {
        let api = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/Homebrew/api", isDirectory: true)
        let new = (try? FileManager.default.contentsOfDirectory(at: api.appendingPathComponent("internal"), includingPropertiesForKeys: nil)) ?? []
        return new.filter { $0.lastPathComponent.hasSuffix(".jws.json") && !$0.lastPathComponent.hasPrefix("formula") } + [api.appendingPathComponent("cask.jws.json")]
    }

    /// Apps in the given folders and one level of folders inside them, without Apple's own and without ReleaseSync. Links to elsewhere aren't followed.
    nonisolated static func findApps(in folders: [URL]) -> [ScannedApp] {
        let fm = FileManager.default
        var apps: [ScannedApp] = []
        var seen = Set<String>()
        func look(_ dir: URL, depth: Int) {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { return }
            for url in items.prefix(2000) {
                guard let kind = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]), kind.isDirectory == true, kind.isSymbolicLink != true else { continue }
                if url.pathExtension.lowercased() == "app" {
                    guard seen.insert(url.path).inserted, let app = read(url) else { continue }
                    apps.append(app)
                } else if depth == 0 { look(url, depth: 1) }
            }
        }
        for f in folders { look(f.resolvingSymlinksInPath(), depth: 0) }
        return apps
    }

    nonisolated static func read(_ app: URL) -> ScannedApp? {
        guard let data = readFile(app.appendingPathComponent("Contents/Info.plist"), max: 4_000_000), let dict = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { return nil }
        let id = dict["CFBundleIdentifier"] as? String
        if id?.hasPrefix("com.apple.") == true || (id != nil && id == Bundle.main.bundleIdentifier) { return nil }
        func text(_ key: String) -> String? { (dict[key] as? String).flatMap { isBlankText($0) ? nil : $0 } }
        let updater = readFile(app.appendingPathComponent("Contents/Resources/app-update.yml"), max: 64_000).flatMap { AppMatcher.project(inElectronUpdater: String(decoding: $0, as: UTF8.self)) }
        return ScannedApp(name: text("CFBundleDisplayName") ?? text("CFBundleName") ?? app.deletingPathExtension().lastPathComponent, bundleId: id,
                          version: text("CFBundleShortVersionString") ?? text("CFBundleVersion"), path: app.path, updateFeed: text("SUFeedURL"),
                          projects: [updater].compactMap { $0 } + AppMatcher.projects(inInfoPlist: dict),
                          fromAppStore: FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/_MASReceipt/receipt").path))
    }

    /// An ordinary file's contents, if it isn't unreasonably big. (Anything else, like a pipe, could keep the scan waiting for ever.)
    nonisolated private static func readFile(_ url: URL, max: Int) -> Data? {
        guard let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true, (values.fileSize ?? 0) <= max else { return nil }
        return try? Data(contentsOf: url)
    }
}
