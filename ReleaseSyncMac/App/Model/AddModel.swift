import Foundation
import Observation
import ReleaseSyncKit

/// Finding a project and adding it to the library (the Windows add dialog): look it up, show what it offers for the Mac, add it, and install it
/// if asked. When the app is already on this Mac, that copy is kept up to date instead of installing a second one.
@MainActor
@Observable
final class AddModel {
    struct Preview: Equatable {
        var info: RepoInfo
        /// What has been published, newest first, without drafts.
        var releases: [ReleaseInfo] = []
        var includePrereleases = false
        /// The version the person picked (nil: the latest).
        var tag: String?
        /// The file the person picked (nil: the best one for this Mac).
        var asset: AssetInfo?
        var inLibrary = false

        var latest: ReleaseInfo? { ReleaseStore.select(releases, includePrereleases: includePrereleases) }
        var release: ReleaseInfo? { tag.flatMap { t in releases.first { $0.tag == t } } ?? latest }
        /// Downloads that could install on this Mac, best first.
        var choices: [AssetInfo] { MacAssets.choices(release?.assets) }
        var automatic: AssetInfo? { MacAssets.pick(release?.assets) }
        var chosen: AssetInfo? { asset ?? automatic }
        var key: String { SyncApp.makeKey(source: info.source, owner: info.ownerLogin, repo: info.name) }
    }

    enum Stage: Equatable {
        case closed
        case loading(String)
        case preview(Preview)
        case failed(String)
    }

    private(set) var stage = Stage.closed
    /// GitHub's allowance is used up, so trying again doesn't help until it resets or a token is added.
    private(set) var limitReached = false
    /// The project's address is known and nothing says it doesn't exist, so it can be added without its details.
    private(set) var canAddAnyway = false
    /// A few facts that help decide whether to trust the project.
    private(set) var hints: [ProjectHint] = []

    // what the person chose in the window
    var installNow = true
    var group = ""
    var folder: URL?
    var followSource = false
    /// "I already have this": keep track of the copy on this Mac instead of installing one.
    var haveIt = false
    /// The copy on this Mac: found by name or update address, pointed at by the person, or the one Scan Mac was looking at.
    private(set) var copy: ScannedApp?
    /// The copy was found by ReleaseSync, so the person may say it isn't the one.
    private(set) var copyWasFound = false
    /// The version typed by someone whose copy ReleaseSync doesn't know the place of.
    var haveVersion = ""

    /// From Settings: whether "install it now" starts ticked, whether new apps follow pre-releases, and whether facts about trust are shown.
    var installAfterAdding: () -> Bool = { true }
    var newAppsIncludePrereleases: () -> Bool = { false }
    var showsHints: () -> Bool = { true }
    /// The apps on this Mac (the real app looks in the Applications folders; tests and the demo have none).
    var findApps: () async -> [ScannedApp] = { [] }
    /// Set where the models are put together: going to a page, searching on the Discover page, showing a developer, showing an app's details,
    /// what to do when this window opens, and when a project has been picked for an app from Scan Mac.
    var showPage: (Page) -> Void = { _ in }
    var searchDiscover: (String, ScannedApp?) -> Void = { _, _ in }
    var showOwner: (_ source: String, _ login: String) -> Void = { _, _ in }
    var showApp: (SyncApp) -> Void = { _ in }
    var opened: () -> Void = {}
    var picked: () -> Void = {}

    private let library: LibraryModel
    private let install: InstallModel
    private let toasts: Toasts
    private let log: ActivityLog
    private struct Request { var ref: RepoRef; var known: RepoInfo?; var existing: ScannedApp? }
    private var request: Request?
    private var lookup = 0

    init(library: LibraryModel, install: InstallModel, toasts: Toasts, log: ActivityLog) {
        self.library = library; self.install = install; self.toasts = toasts; self.log = log
    }

    #if DEBUG
    /// Opens the window on made-up data (the demo and the screenshots).
    func show(demo preview: Preview, hints: [ProjectHint] = [], copy: ScannedApp? = nil, installNow: Bool = true) {
        self.hints = hints; self.copy = copy; copyWasFound = copy != nil; haveIt = copy != nil; self.installNow = installNow; stage = .preview(preview)
    }
    func show(failure: String, limit: Bool) { limitReached = limit; canAddAnyway = true; stage = .failed(failure) }
    #endif

    var isOpen: Bool { stage != .closed }
    func close() { lookup += 1; stage = .closed }

    // MARK: looking up

    /// Whatever the person typed: a link or owner/repo opens the Add window; a link to a developer shows their projects; anything else is a search.
    func open(_ input: String) async { await open(input, existing: nil) }

    /// The same, for an app that is already on this Mac (from Scan Mac): the project that is picked in the end gets linked to that copy.
    func open(_ input: String, existing: ScannedApp?) async {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard !library.isDemo else { toasts.show("This is a demo, so nothing is looked up.", .info); return }
        if let ref = RepoRef.parse(text) { await look(Request(ref: ref, existing: existing)) }
        else if existing == nil, text.range(of: #"^(https?://)?(www\.)?github\.com/[^/?#\s]+/?$"#, options: [.regularExpression, .caseInsensitive]) != nil, let login = StarsStore.cleanUser(text) { showOwner("github", login) }
        else { close(); searchDiscover(text, existing) }
    }

    func open(repo: RepoInfo) async { await open(repo: repo, existing: nil) }

    func open(repo: RepoInfo, existing: ScannedApp?) async {
        guard !library.isDemo else { toasts.show("This is a demo, so nothing is looked up.", .info); return }
        await look(Request(ref: RepoRef(source: repo.source, owner: repo.ownerLogin, repo: repo.name), known: repo, existing: existing))
    }

    func retry() async { if let request { await look(request) } }

    private func look(_ wanted: Request) async {
        lookup += 1
        let mine = lookup
        request = wanted
        hints = []; copy = wanted.existing; copyWasFound = false; haveIt = wanted.existing != nil; haveVersion = ""; group = ""; folder = nil; followSource = false; limitReached = false; canAddAnyway = false
        stage = .loading("Looking up \(wanted.ref.owner)/\(wanted.ref.repo) and its latest release…")
        opened()
        if library.doc == nil { library.load() }
        if showInLibrary(wanted.ref) { await lookForCopy(mine); return }
        await library.prepareClient()
        let client = library.sourceClient
        do {
            let ref = try await client.resolve(wanted.ref)
            guard mine == lookup else { return }
            request?.ref = ref
            if showInLibrary(ref) { await lookForCopy(mine); return }
            let info: RepoInfo
            // a project from a search or a list comes with everything its page says; one from Try later only with a summary
            if let known = wanted.known, known.createdAt != nil { info = known } else { info = try await client.recentRepo(source: ref.source, owner: ref.owner, repo: ref.repo) }
            var releases: [ReleaseInfo] = []
            do { releases = try await client.recentReleases(source: info.source, owner: info.ownerLogin, repo: info.name).releases.filter { !$0.draft && !$0.tag.isEmpty } }
            catch let e as SourceError where !e.rateLimited && e.status != 0 {}          // some sites answer "not found" for a project that has never published anything
            let apps = await findApps()
            await library.meter.update(from: client)
            guard mine == lookup else { return }
            if showInLibrary(RepoRef(source: info.source, owner: info.ownerLogin, repo: info.name)) { await lookForCopy(mine); return }          // it was renamed, and is here under its new name
            var p = Preview(info: info, releases: releases, includePrereleases: newAppsIncludePrereleases())
            if p.latest == nil && !releases.isEmpty { p.includePrereleases = true }          // nothing but pre-releases so far: without them there would be nothing to follow
            installNow = installAfterAdding() && p.chosen != nil
            if copy == nil { adoptFound(ExistingCopy.find(info, downloads: p.latest?.assets ?? [], among: untracked(apps, except: p.key))) }
            if showsHints() { hints = ProjectHint.about(info, latest: p.latest, owner: nil) }
            stage = .preview(p)
            await lookAtOwner(info, p.latest, mine)
        } catch {
            guard mine == lookup else { return }
            await library.meter.update(from: client)
            let problem = error as? SourceError
            limitReached = problem?.rateLimited == true
            canAddAnyway = problem?.status != 404 && request?.ref.source.hasPrefix("unknown:") == false
            stage = .failed(error.localizedDescription)
        }
    }

    /// One more request, for how old the publisher's account is; left out when few are left.
    private func lookAtOwner(_ info: RepoInfo, _ latest: ReleaseInfo?, _ mine: Int) async {
        let left = library.meter.status.remaining
        guard showsHints(), info.source == "github", left < 0 || left > 15, let owner = try? await library.sourceClient.user(info.ownerLogin), mine == lookup else { return }
        hints = ProjectHint.about(info, latest: latest, owner: owner)
        await library.meter.update(from: library.sourceClient)
    }

    /// An app that is already in the library is shown from what is known, without asking anyone.
    private func showInLibrary(_ ref: RepoRef) -> Bool {
        let key = SyncApp.makeKey(source: ref.source, owner: ref.owner, repo: ref.repo)
        guard let app = library.apps.first(where: { $0.key == key }) else { return false }
        let known = library.releases[key]
        var info = RepoInfo()
        info.source = app.source; info.ownerLogin = app.owner; info.name = app.repo; info.fullName = app.fullName
        info.description = known?.meta?.description; info.language = known?.meta?.language; info.stars = known?.meta?.stars ?? 0; info.topics = known?.meta?.topics ?? []; info.avatarUrl = known?.meta?.avatarUrl
        let releases = (known?.releases ?? []).map { s -> ReleaseInfo in
            var r = ReleaseInfo(); r.tag = s.tag; r.name = s.name; r.body = s.notes; r.publishedAt = s.published; r.prerelease = s.prerelease; r.htmlUrl = s.url; r.assets = s.assets
            return r
        }
        installNow = false
        stage = .preview(Preview(info: info, releases: releases, includePrereleases: app.includePrereleases, inLibrary: true))
        return true
    }

    // MARK: the copy already on this Mac

    private func untracked(_ apps: [ScannedApp], except key: String) -> [ScannedApp] {
        let taken = Set(install.records.filter { $0.key != key }.map(\.value.bundlePath))
        return apps.filter { !taken.contains($0.path) }
    }

    private func adoptFound(_ app: ScannedApp?) { copy = app; copyWasFound = app != nil; haveIt = app != nil }

    /// For an app that is in the library but not known to be installed: is it on this Mac already?
    private func lookForCopy(_ mine: Int) async {
        guard copy == nil, case .preview(let p) = stage, install.records[p.key] == nil else { return }
        let apps = await findApps()
        guard mine == lookup, copy == nil, case .preview(let now) = stage, now.key == p.key else { return }
        adoptFound(ExistingCopy.find(p.info, downloads: p.latest?.assets ?? [], among: untracked(apps, except: p.key)))
    }

    /// "That isn't it": the found app has nothing to do with this project.
    func dismissCopy() { adoptFound(nil); haveVersion = "" }

    /// The person points at the app themselves.
    func useCopy(at url: URL) async {
        let app = await Task.detached { ScanModel.read(url) }.value
        guard let app else { toasts.show("That isn't an app ReleaseSync can keep up to date. Choose a .app that didn't come with macOS.", .warn); return }
        copy = app; copyWasFound = false; haveIt = true
    }

    /// Links the copy on this Mac to an app that is already in the library.
    func keepCopyForLibraryApp() async {
        guard case .preview(let p) = stage, p.inLibrary, let copy, let app = library.apps.first(where: { $0.key == p.key }) else { return }
        close()
        if library.releases[p.key] == nil { await library.checkApp(p.key) }
        await install.adopt(copy, as: app, info: library.releases[p.key])
        picked()
    }

    /// Opens the details of an app that is already in the library.
    func openInLibrary() {
        guard case .preview(let p) = stage, let app = library.apps.first(where: { $0.key == p.key }) else { return }
        close(); showPage(.library); showApp(app)
    }

    // MARK: choosing

    private func change(_ edit: (inout Preview) -> Void) {
        guard case .preview(var p) = stage else { return }
        edit(&p)
        stage = .preview(p)
    }

    func choose(_ asset: AssetInfo?) { change { $0.asset = asset } }
    func chooseVersion(_ tag: String) { change { $0.tag = $0.latest?.tag == tag ? nil : tag; $0.asset = nil } }
    func setIncludePrereleases(_ on: Bool) { change { $0.includePrereleases = on; $0.tag = nil; $0.asset = nil } }

    /// Whether pressing Add can install something right away.
    func canInstall(_ p: Preview) -> Bool { p.chosen != nil && !haveIt && !followSource && !p.inLibrary }

    /// Puts the chosen file in the Downloads folder without adding anything.
    func downloadOnly() async {
        guard case .preview(let p) = stage, let release = p.release, let asset = p.chosen else { return }
        var app = SyncApp()
        app.key = p.key; app.source = p.info.source; app.owner = p.info.ownerLogin; app.repo = p.info.name
        await install.downloadOnly(app, tag: release.tag, asset: asset, files: release.assets)
    }

    // MARK: adding

    /// A pattern that matches the chosen file again in later releases (the version numbers can change): the name with each run of digits and dots made flexible.
    static func assetPattern(for name: String) -> String {
        let digits = try! NSRegularExpression(pattern: #"\d+(?:\.\d+)*"#)
        var out = "^", last = name.startIndex
        for m in digits.matches(in: name, range: NSRange(name.startIndex..., in: name)) {
            guard let r = Range(m.range, in: name) else { continue }
            out += NSRegularExpression.escapedPattern(for: String(name[last..<r.lowerBound])) + #"[0-9.]+"#
            last = r.upperBound
        }
        return out + NSRegularExpression.escapedPattern(for: String(name[last...])) + "$"
    }

    func add() async {
        guard case .preview(let p) = stage, !p.inLibrary else { return }
        let info = p.info, key = p.key
        let installing = installNow && canInstall(p), source = followSource, group = self.group, folder = self.folder, keep = haveIt, copy = self.copy, version = haveVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = p.asset.flatMap { $0 != p.automatic ? Self.assetPattern(for: $0.name) : nil }
        let problem = await library.edit { doc, now in
            guard LibraryEdits.addApp(source: info.source, owner: info.ownerLogin, repo: info.name, assetPattern: pattern, includePrereleases: p.includePrereleases, in: &doc, now: now) else { return false }
            if !group.isEmpty { _ = LibraryEdits.setGroup(key, group, addingGroup: !Categorizer.allCategories.contains(group), in: &doc, now: now) }
            if source { _ = LibraryEdits.setTrackSource(key, true, in: &doc, now: now) }
            return true
        }
        if let problem { toasts.show(problem, .error); return }
        close()
        log.add("Added \(info.fullName)", .success)
        if !keep, let folder { install.setCustomFolder(folder, for: key) }
        await library.sourceClient.reuseOnce(info)          // its details are already here
        await library.checkApp(key)
        guard let app = library.apps.first(where: { $0.key == key }) else { return }
        let release = library.releases[key]
        if keep, let copy { await install.adopt(copy, as: app, info: release) }
        else if keep {
            let have = version.isEmpty ? release?.latestTag ?? "" : version
            if !have.isEmpty { await install.markInstalled(app, version: have) }
            toasts.show("Added \(app.title), tracking your existing install", .success)
        } else if installing, let release, let tag = p.release?.tag {
            toasts.show("Added \(app.title). Installing \(tag)…", .info)
            picked()
            if p.tag == nil && p.asset == nil { await install.install(app, info: release) } else { await install.install(app, info: release, tag: tag, asset: p.asset) }
            return
        } else { toasts.show("Added \(app.title) to your library", .success) }
        picked()
    }

    /// Adds a project whose details can't be read right now (no allowance left, no connection). They fill in at the next check.
    func addAnyway() async {
        guard case .failed = stage, canAddAnyway, let request else { return }
        let ref = request.ref, key = SyncApp.makeKey(source: ref.source, owner: ref.owner, repo: ref.repo), pre = newAppsIncludePrereleases()
        if let problem = await library.edit({ LibraryEdits.addApp(source: ref.source, owner: ref.owner, repo: ref.repo, includePrereleases: pre, in: &$0, now: $1) }) { toasts.show(problem, .error); return }
        close()
        log.add("Added \(ref.owner)/\(ref.repo)", .success)
        toasts.show("Added \(ref.repo). Its details fill in at the next check.", .success)
        if let existing = request.existing, let app = library.apps.first(where: { $0.key == key }) { await install.adopt(existing, as: app, info: nil) }
        picked()
    }

    func saveForLater(_ info: RepoInfo) async {
        guard !library.isDemo else { toasts.show("This is a demo, so nothing is saved.", .info); return }
        await withPermission { [self] in
            let problem = await library.edit { LibraryEdits.saveForLater(info, in: &$0, now: $1) }
            if let problem { toasts.show(problem, .error) } else { log.add("Saved \(info.fullName) to Try later", .info); toasts.show("Saved \(info.name) to Try later", .success) }
        }
    }

    /// Saves a project for later, or takes it off the list again.
    func toggleTryLater(_ info: RepoInfo) async {
        let key = SyncApp.makeKey(source: info.source, owner: info.ownerLogin, repo: info.name)
        if let item = library.tryLater.first(where: { $0.key == key }) { await removeFromTryLater(item) } else { await saveForLater(info) }
    }

    func setNote(_ text: String, for item: TryLaterItem) async {
        guard !library.isDemo, text.trimmingCharacters(in: .whitespacesAndNewlines) != (item.note ?? "") else { return }
        let key = item.key
        if let problem = await library.edit({ LibraryEdits.setTryLaterNote(key, text, in: &$0, now: $1) }) { toasts.show(problem, .error) }
    }

    /// Opens a Try later item's page to add it to the library.
    func open(_ item: TryLaterItem) async {
        await open(repo: item.info)
    }

    func removeFromTryLater(_ item: TryLaterItem) async {
        await withPermission { [self] in
            let key = item.key
            let problem = await library.edit { LibraryEdits.removeTryLater(key, in: &$0, now: $1) }
            if let problem { toasts.show(problem, .error) } else { log.add("Removed \(item.fullName) from Try later", .info); toasts.show("Removed \(item.repo) from Try later", .info) }
        }
    }

    // MARK: importing a list

    private(set) var importStatus = ""
    private(set) var isImporting = false

    /// Adds every project in `text` (links, owner/repo lines, or a ReleaseSync or Obtainium export) in one go.
    func importList(_ text: String, group: String, installAfter: Bool) async {
        guard !isImporting else { return }
        guard !library.isDemo else { importStatus = "This is a demo, so nothing is imported."; return }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { importStatus = "Paste some project links or choose a file first."; return }
        let parsed = Importer.parse(text)
        let known = Set(library.apps.map(\.key))
        let fresh = parsed.entries.filter { !known.contains($0.key) }
        let already = parsed.entries.count - fresh.count
        if fresh.isEmpty {
            importStatus = parsed.entries.isEmpty ? "No project links were found in that." : "All \(already) projects are already in your library."
            return
        }
        isImporting = true
        defer { isImporting = false }
        let chosenGroup = group.trimmingCharacters(in: .whitespacesAndNewlines)
        await withPermission { [self] in
            importStatus = "Importing \(fresh.count)…"
            let problem = await library.edit { doc, now in
                var changed = false
                for e in fresh {
                    if LibraryEdits.addApp(source: e.source, owner: e.owner, repo: e.repo, includePrereleases: newAppsIncludePrereleases(), in: &doc, now: now) {
                        changed = true
                        let key = e.key
                        if let name = e.name, !name.isEmpty, name.caseInsensitiveCompare(e.repo) != .orderedSame { _ = LibraryEdits.setDisplayName(key, name, in: &doc, now: now) }
                        if e.prereleases { _ = LibraryEdits.setIncludePrereleases(key, true, in: &doc, now: now) }
                        let g = !chosenGroup.isEmpty ? chosenGroup : (e.group ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        if !g.isEmpty { _ = LibraryEdits.setGroup(key, g, addingGroup: !Categorizer.allCategories.contains(g), in: &doc, now: now) }
                    }
                }
                return changed
            }
            if let problem { importStatus = problem; toasts.show(problem, .error); return }
            importStatus = "Looking them up…"
            let stopped = await library.checkForUpdates(manual: false)?.stoppedEarly == true
            // a check that was already running (or was cut short) left some out
            if !stopped { for e in fresh where library.releases[e.key]?.lastChecked == nil { await library.checkApp(e.key) } }
            // a link that leads nowhere isn't kept; one that couldn't be looked at just now is, and fills in at the next check
            let gone = fresh.filter { library.releases[$0.key]?.repoMissing == true }
            if !gone.isEmpty {
                await library.edit { doc, now in for e in gone { _ = LibraryEdits.removeApp(e.key, in: &doc, now: now) }; return true }
                for e in gone { log.add("Import: \(e.owner)/\(e.repo) can't be found, so it wasn't added", .warn) }
            }
            let n = fresh.count - gone.count, did = "Imported \(n) project\(n == 1 ? "" : "s")"
            var parts = [did]
            if already > 0 { parts.append("\(already) already in your library") }
            if !gone.isEmpty { parts.append("\(gone.count) couldn't be found (see Activity)") }
            if parsed.skipped > 0 { parts.append("\(parsed.skipped) skipped (no project link)") }
            if stopped { parts.append("the details of some fill in later, because GitHub's allowance for requests is nearly used up") }
            importStatus = parts.joined(separator: "  ·  ")
            log.add(importStatus, n > 0 ? .success : .warn); toasts.show(did + (gone.isEmpty ? "" : ", \(gone.count) couldn't be found"), gone.isEmpty ? .success : .warn)
            if installAfter {
                for e in fresh {
                    let key = e.key
                    if let app = library.apps.first(where: { $0.key == key }), let info = library.releases[key] { await self.install.install(app, info: info) }
                }
            }
        }
    }

    // MARK: asking before the first change

    /// Runs `work`. (Changes to the library are saved on this Mac straight away; no account or setup is needed.)
    private func withPermission(_ work: @escaping () async -> Void) async {
        if library.doc == nil { library.load() }
        await work()
    }
}
