import AppKit
import Foundation
import Observation
import ReleaseSyncKit
import UniformTypeIdentifiers

/// Everything that can be done with an app in the library, in one place, so its menu, its card, the details drawer and the Updates page all do
/// the same thing and say the same words. Asks first where the Windows app does.
@MainActor
@Observable
final class AppActions {
    private let library: LibraryModel
    private let install: InstallModel
    private let prefs: ViewPrefs
    private let toasts: Toasts
    private let log: ActivityLog
    private let nav: Navigator

    /// The question on screen, if any.
    var prompt: AppPrompt?
    /// Pointing an app at another repository, while that window is open.
    var relinking: RelinkModel?
    /// Apps whose releases are being looked up one by one right now.
    private(set) var checking = Set<String>()
    /// What the Library page shows. Kept here so it is still the same after a look at another page.
    var status = LibraryLayout.Status.all
    var query = ""
    /// The same for the Try later page.
    var tryType = ""
    var tryQuery = ""
    var tryFolded = Set<String>()

    /// Opens a project's details window, or its developer's page. Nothing in the menus offers these until the screens that show them have set them.
    @ObservationIgnored var showDetails: ((SyncApp) -> Void)?
    @ObservationIgnored var showDeveloper: ((SyncApp) -> Void)?
    // the Mac's own panels and the browser (tests put their own in)
    @ObservationIgnored var chooseFolder: (_ message: String, _ start: URL?) async -> URL? = AppActions.folderPanel
    @ObservationIgnored var chooseApp: (_ message: String) async -> URL? = AppActions.appPanel
    @ObservationIgnored var openLink: (URL) -> Void = { NSWorkspace.shared.open($0) }

    init(library: LibraryModel, install: InstallModel, prefs: ViewPrefs, toasts: Toasts, log: ActivityLog, nav: Navigator) {
        self.library = library; self.install = install; self.prefs = prefs; self.toasts = toasts; self.log = log; self.nav = nav
    }

    private func info(_ app: SyncApp) -> AppRelease? { library.releases[app.key] }
    func facts(_ app: SyncApp) -> ReleaseFacts { install.facts(app, info(app)) }
    /// The app as it is in the library now (a card or a question may be holding an older copy).
    private func current(_ app: SyncApp) -> SyncApp { library.apps.first { $0.key == app.key } ?? app }
    func isBusy(_ app: SyncApp) -> Bool { install.progress(for: app.key) != nil }

    /// Changes the library, and says so if that didn't work.
    @discardableResult
    func change(_ what: (inout SyncDoc, Timestamp) -> Bool) async -> Bool {
        if let problem = await library.edit(what) { toasts.show(problem, .error); return false }
        return true
    }

    // MARK: installing, opening, finding

    /// Installs a version the person picked. Going back to an older one is asked about first.
    func askInstall(_ app: SyncApp, tag: String, asset: AssetInfo?) {
        guard !isBusy(app) else { return }
        let app = current(app), known = info(app)
        let go: @MainActor () -> Void = { [self] in Task { await install.install(app, info: known, tag: tag, asset: asset) } }
        guard install.isOlder(tag, app, known) else { go(); return }
        prompt = AppPrompt(title: "Go back to \(tag)?",
                           message: "You have \(facts(app).installed ?? "a newer version"). ReleaseSync will install \(tag) over it. Its settings and data are left alone, but some apps can't read what a newer version of themselves has saved.",
                           ok: "Install the older version") { _, _ in go(); return nil }
    }

    func installOrUpdate(_ app: SyncApp) async { await install.install(current(app), info: info(app)) }

    /// Whether the version that is installed can be put back in place: it has to be one whose files are known.
    func canReinstall(_ app: SyncApp) -> Bool { facts(app).isInstalled && !isBusy(app) && reinstallTag(app) != nil }

    /// The installed version when its files are still listed, else the latest one.
    private func reinstallTag(_ app: SyncApp) -> String? {
        let f = facts(app), usable = { (assets: [AssetInfo]?) in MacAssets.pick(assets, pattern: app.assetPattern) != nil || (app.trackSource && assets?.isEmpty == false) }
        if let have = f.installed, have == f.latestTag ? usable(f.info?.assets) : usable(f.info?.releases.first(where: { $0.tag == have })?.assets) { return have }
        return f.hasRelease && usable(f.info?.assets) ? f.latestTag : nil
    }

    func askReinstall(_ app: SyncApp) {
        guard !isBusy(app), let tag = reinstallTag(app) else { toasts.show("No Mac download found for \(app.title), so nothing was changed.", .warn); return }
        let same = tag == facts(app).installed, version = VersionUtil.clean(tag)
        prompt = AppPrompt(title: app.trackSource ? "Download \(app.title)'s source again?" : "Reinstall \(app.title)?",
                           message: app.trackSource ? "ReleaseSync will download \(tag) again and replace the files it put there before. Your own files in that folder are kept."
                                                    : "ReleaseSync will install version \(version) over the current copy. Its settings and data are left alone.",
                           ok: app.trackSource ? "Download again" : "Reinstall") { [self] _, _ in
            Task {
                if same { await install.reinstall(current(app), info: info(app)) } else { await install.install(current(app), info: info(app), tag: tag) }
            }
            return nil
        }
    }

    func open(_ app: SyncApp) {
        if install.canOpen(app) { install.open(app) } else { toasts.show("\(app.title) isn't where it was installed any more.", .info) }
    }

    func showLocation(_ app: SyncApp) {
        if install.canOpen(app) { install.reveal(app) } else { toasts.show("Couldn't find where \(app.title) is. Choose Manage, then Show where it is.", .info) }
    }

    /// Moves the installed app somewhere else. The engine checks the folder, and asks to quit the app if it is open.
    func move(_ app: SyncApp) async {
        guard !isBusy(app) else { return }
        guard let folder = await chooseFolder("Choose where to move \(app.title).", install.records[app.key].map { URL(fileURLWithPath: $0.bundlePath).deletingLastPathComponent() }) else { return }
        let from = install.records[app.key].map { Self.short(URL(fileURLWithPath: $0.bundlePath).deletingLastPathComponent()) } ?? ""
        prompt = AppPrompt(title: "Move \(app.title)?",
                           message: "From \(from)\nTo \(Self.short(folder))\n\nThe old copy is only removed once everything is safely in the new place. If another app has the old location saved in its own settings, you'd need to change that there.",
                           ok: "Move") { [self] _, _ in
            Task { await install.move(current(app), to: folder) }
            return nil
        }
    }

    /// Says the latest release is the one that is installed (for an app that updates itself, or that was installed by hand).
    func markInstalled(_ app: SyncApp) async {
        let f = facts(app)
        guard f.hasRelease else { return }
        await install.markInstalled(current(app), version: f.latestTag)
        if facts(app).installed == f.latestTag { toasts.show("\(app.title) marked as installed (\(f.latestTag))", .success) }
    }

    /// The person shows where the app already is, so it can be opened, updated and removed from here.
    func locate(_ app: SyncApp) async {
        guard let url = await chooseApp("Choose \(app.title) on this Mac.") else { return }
        await install.locate(current(app), at: url, info: info(app))
    }

    /// Chooses the folder an app goes to when it is installed. The source code of a project gets its own folder inside one that already holds other things.
    func chooseInstallFolder(_ app: SyncApp) async {
        let message = app.trackSource ? "Choose where \(app.title)'s source code should go. If the folder isn't empty, ReleaseSync puts it in its own folder inside." : "Choose where \(app.title) should be installed."
        guard var folder = await chooseFolder(message, install.customFolder(for: app.key)) else { return }
        let own = InstallPlanner.safeName(app.repo)
        if app.trackSource, folder.lastPathComponent.caseInsensitiveCompare(own) != .orderedSame, await Self.holdsSomething(folder) { folder.appendPathComponent(own, isDirectory: true) }
        install.setCustomFolder(folder, for: app.key)
        toasts.show("\(app.title) will go to \(Self.short(folder)) the next time it's installed. The current copy isn't moved.", .info)
    }

    func resetInstallFolder(_ app: SyncApp) {
        install.setCustomFolder(nil, for: app.key)
        toasts.show("\(app.title) goes back to the default install location.", .info)
    }

    func askRestore(_ backup: InstallModel.Backup, of app: SyncApp) {
        prompt = AppPrompt(title: "Restore \(app.title) from this backup?",
                           message: "\(backup.version), from \(Timestamp(backup.date).friendlyAgo). It goes back in place of the version you have now, which is kept as a backup in its turn.", ok: "Restore it") { [self] _, _ in
            Task { await install.restore(backup, of: current(app)) }
            return nil
        }
    }

    // MARK: checking

    func check(_ app: SyncApp) async {
        guard !checking.contains(app.key) else { return }
        guard !library.isDemo else { toasts.show("This is a demo, so nothing is looked up.", .info); return }
        if let problem = await look(app, fresh: false) { toasts.show(problem, .error); return }
        let f = facts(current(app))
        if f.hasUpdate { toasts.show("\(app.title) has an update: \(f.latestTag)", .info) }
        else if f.isInstalled { toasts.show("\(app.title) is up to date", .success) }
        else { toasts.show("\(app.title)'s latest version is \(f.latestTag)", .success) }
    }

    private func look(_ app: SyncApp, fresh: Bool) async -> String? {
        checking.insert(app.key)
        defer { checking.remove(app.key) }
        let problem = await library.checkApp(app.key, fresh: fresh)
        await install.reconcile(releases: library.releases)          // it may have updated itself
        return problem
    }

    /// Skips the latest version, or stops skipping it.
    func toggleSkip(_ app: SyncApp) async {
        let app = current(app), f = facts(app)
        guard f.hasRelease else { return }
        let skipped = f.isSkipped
        guard await change({ LibraryEdits.setSkippedVersion(app.key, skipped ? nil : f.latestTag, in: &$0, now: $1) }) else { return }
        toasts.show(skipped ? "\(app.title): \(f.latestTag) is no longer skipped" : "Skipped \(f.latestTag) for \(app.title). You'll be told about the next release.", .info)
    }

    /// Switches between a project's releases and its source code. What's installed stays installed, and the check shows whether there's anything newer.
    func toggleSource(_ app: SyncApp) async {
        let app = current(app), on = !app.trackSource
        guard !isBusy(app), !checking.contains(app.key), await change({ LibraryEdits.setTrackSource(app.key, on, in: &$0, now: $1) }) else { return }
        log.add("\(app.title) now follows its \(on ? "source code" : "releases")", .info)
        let problem = await look(app, fresh: true)
        if let problem { toasts.show("\(app.title): \(problem)", .error) }
        else { toasts.show(on ? "\(app.title) now follows its source code: \(facts(current(app)).latestTag)" : "\(app.title) now follows its releases", .success) }
    }

    func setPrereleases(_ app: SyncApp, _ on: Bool) async {
        guard await change({ LibraryEdits.setIncludePrereleases(app.key, on, in: &$0, now: $1) }) else { return }
        if let problem = await look(app, fresh: false) { toasts.show("\(app.title): \(problem)", .warn) }
    }

    // MARK: organizing

    func toggleFavorite(_ app: SyncApp) async {
        let on = !current(app).pinned
        await change { LibraryEdits.setFavorite(app.key, on, in: &$0, now: $1) }
    }

    func toggleHidden(_ app: SyncApp) async {
        let on = !current(app).hidden
        guard await change({ LibraryEdits.setHidden(app.key, on, in: &$0, now: $1) }) else { return }
        if on, nav.drawerApp?.key == app.key { nav.closeDrawer() }
        toasts.show(on ? "Hid \(app.title). Find it under Library, Hidden." : "\(app.title) is back in your library", .info)
    }

    /// The groups an app can be moved to: your own, then (with automatic groups on) the types. The first one, with an empty name, is "no group of its own".
    var groupChoices: [(title: String, name: String)] {
        let own = library.customGroups.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        let types = prefs.autoGroups ? Categorizer.allCategories.filter { !own.contains($0) } : []
        return [(automaticGroupTitle, "")] + (own + types).map { ($0, $0) }
    }
    var automaticGroupTitle: String { prefs.autoGroups ? "Automatic (by type)" : "No group" }

    func displayGroup(_ app: SyncApp) -> String { LibraryLayout.displayGroup(app, autoGroups: prefs.autoGroups, info: info(app)) }

    func moveToGroup(_ app: SyncApp, _ name: String) async {
        var bare = current(app); bare.group = nil
        let home = displayGroup(bare)
        let automatic = name.isEmpty || name == LibraryLayout.ungrouped || (prefs.autoGroups && name == home)
        let own = library.customGroups.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
        guard await change({ LibraryEdits.setGroup(app.key, automatic ? nil : name, addingGroup: own, in: &$0, now: $1) }) else { return }
        toasts.show(automatic ? "\(app.title) is back in \(home)" : "Moved \(app.title) to \(name)", .success)
    }

    /// An app dropped on a group. Only something dragged out of the library counts.
    func drop(_ keys: [String], on group: String) -> Bool {
        let apps = keys.compactMap { key in library.apps.first { $0.key == key } }.filter { displayGroup($0) != group }
        for app in apps { Task { await moveToGroup(app, group) } }
        return !apps.isEmpty
    }

    private func groupExists(_ name: String) -> Bool {
        let shown = library.apps.map(displayGroup)
        return (library.customGroups + shown + Categorizer.allCategories).contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    private func problem(withGroupName name: String, except old: String? = nil) -> String? {
        if name.isEmpty { return "Give the group a name." }
        if let old, name.caseInsensitiveCompare(old) == .orderedSame { return nil }
        return groupExists(name) ? "A group with that name already exists." : nil
    }

    func askNewGroup(for app: SyncApp? = nil) {
        prompt = AppPrompt(title: "New group",
                           message: app.map { "Create a group and move \($0.title) into it." } ?? "Groups let you organize your library your own way. Drag apps onto a group to fill it.",
                           ok: "Create group", placeholder: "e.g. Work tools") { [self] text, _ in
            let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let problem = problem(withGroupName: name) { return problem }
            Task {
                let done = await change { doc, now in app.map { LibraryEdits.setGroup($0.key, name, in: &doc, now: now) } ?? LibraryEdits.addGroup(name, in: &doc, now: now) }
                if done { toasts.show("Created group “\(name)”", .success) }
            }
            return nil
        }
    }

    /// `renamed` hears the new name, so a page that is showing only this group can follow it.
    func askRenameGroup(_ old: String, renamed: @escaping @MainActor (String) -> Void = { _ in }) {
        prompt = AppPrompt(title: "Rename group", ok: "Rename", placeholder: "e.g. Work tools", text: old) { [self] text, _ in
            let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let problem = problem(withGroupName: name, except: old) { return problem }
            Task { if await change({ LibraryEdits.renameGroup(old, to: name, in: &$0, now: $1) }) { renamed(name) } }
            return nil
        }
    }

    func askDeleteGroup(_ name: String) {
        let inside = library.apps.filter { $0.group?.caseInsensitiveCompare(name) == .orderedSame }.count
        prompt = AppPrompt(title: "Delete “\(name)”?",
                           message: inside == 0 ? "This group is empty." : "The \(inside) app\(inside == 1 ? "" : "s") inside go\(inside == 1 ? "es" : "") back to \(inside == 1 ? "its" : "their") automatic group\(inside == 1 ? "" : "s"). Nothing is uninstalled.",
                           ok: "Delete group", danger: true) { [self] _, _ in
            Task { await change { LibraryEdits.removeGroup(name, in: &$0, now: $1) } }
            return nil
        }
    }

    // MARK: removing

    /// Takes an app out of the library. `always` asks even when the person turned such questions off (a key press is easy to make by accident).
    func askRemove(_ app: SyncApp, always: Bool = false) {
        guard !isBusy(app) else { return }
        let installed = facts(app).isInstalled, removable = installed && install.canOpen(app)
        guard prefs.confirmRemove || always || removable else { Task { await remove(app) }; return }          // one that is here could be removed along with it, so that is always asked
        prompt = AppPrompt(title: "Stop tracking \(app.title)?",
                           message: installed ? "ReleaseSync will stop tracking it and stop checking for updates. The app itself stays on your Mac, untouched." : "ReleaseSync will stop tracking it.",
                           ok: "Stop tracking", check: removable ? (app.trackSource ? "Also delete the files ReleaseSync downloaded (other files in that folder stay)" : "Also move \(app.title) to the Trash") : nil) { [self] _, ticked in
            Task {
                if ticked {
                    await install.uninstall(current(app))
                    guard install.records[app.key] == nil else { return }      // it couldn't be removed, and that has been said
                }
                await remove(app)
            }
            return nil
        }
    }

    private func remove(_ app: SyncApp) async {
        guard await change({ LibraryEdits.removeApp(app.key, in: &$0, now: $1) }) else { return }
        await install.forgetRemoved(app.key)
        if nav.drawerApp?.key == app.key { nav.closeDrawer() }
        log.add("Stopped tracking \(app.fullName)", .info)
        toasts.show("Stopped tracking \(app.title)", .info)
    }

    /// Uninstalls the app but keeps it in the library. When ReleaseSync doesn't know where it is, it can only be shown as not installed.
    func askUninstall(_ app: SyncApp) {
        guard !isBusy(app), facts(app).isInstalled else { return }
        let known = install.canOpen(app)
        let go: @MainActor () -> Void = { [self] in Task { if known { await install.uninstall(current(app)) } else { await install.forgetInstall(current(app)) } } }
        let message = !known ? "ReleaseSync doesn't know where it is, so it won't delete anything. This only marks the app as not installed; you can delete it yourself."
            : app.trackSource ? "This removes only the files ReleaseSync downloaded. Anything else in that folder stays. It stays in your library so you can download it again later."
            : "This moves the app to the Trash. Its settings and data are left alone. It stays in your library so you can reinstall it later."
        prompt = AppPrompt(title: known ? "Uninstall \(app.title)?" : "Mark \(app.title) as uninstalled?", message: message, ok: known ? "Uninstall" : "Mark as uninstalled", danger: known) { _, _ in go(); return nil }
    }

    // MARK: the project

    func openPage(_ app: SyncApp) { if let url = app.url { openLink(url) } }

    /// The page of the latest release, or the project's list of releases.
    func releasesPage(_ app: SyncApp) -> URL? {
        if let s = info(app)?.releaseUrl, let url = URL(string: s), url.scheme == "https" { return url }
        guard let url = app.url else { return nil }
        return app.source.hasPrefix("gitlab") ? url.appendingPathComponent("-/releases") : url.appendingPathComponent("releases")
    }

    func copyLink(_ app: SyncApp) {
        guard let url = app.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        toasts.show("Copied the link to \(app.title)", .success)
    }

    func changeRepository(_ app: SyncApp) { relinking = RelinkModel(app: current(app), library: library) { [weak self] in await self?.relink(app, to: $0) } }

    /// The same window, already searching for the app's name.
    func findBetterMatch(_ app: SyncApp) {
        changeRepository(app)
        guard let model = relinking else { return }
        let name = AppMatcher.cleanName(app.title)
        model.text = name.count > 1 ? name : app.title
        Task { await model.search() }
    }

    /// Returns a problem in plain words, or nil once the app follows the other project.
    private func relink(_ app: SyncApp, to found: RepoInfo) async -> String? {
        let app = current(app), key = SyncApp.makeKey(source: found.source, owner: found.ownerLogin, repo: found.name)
        if key == app.key { return "\(app.title) already follows \(app.fullName)." }
        if library.apps.contains(where: { $0.key == key }) { return "\(found.fullName) is already in your library as another entry." }
        if let problem = await library.edit({ LibraryEdits.relinkApp(app.key, source: found.source, owner: found.ownerLogin, repo: found.name, in: &$0, now: $1) }) { return problem }
        guard let moved = library.apps.first(where: { $0.key == key }) else { return "Couldn't switch to \(found.fullName)." }
        if nav.drawerApp?.key == app.key { nav.open(moved) }
        await install.rekey(from: app.key, to: key)
        relinking = nil
        log.add("\(moved.title) is now linked to \(moved.fullName)", .success)
        let problem = await look(moved, fresh: true), f = facts(moved)
        if let problem { toasts.show("\(moved.title) now follows \(found.fullName). \(problem)", .warn) }
        else { toasts.show("\(moved.title) now follows \(found.fullName)" + (f.hasUpdate ? ". \(f.latestTag) is newer than your \(f.installed ?? "")." : ""), .success) }
        return nil
    }

    // MARK: updates

    /// Apps with an update that can be installed on this Mac.
    var updatable: [(app: SyncApp, info: AppRelease?)] {
        library.apps.filter { !$0.hidden && facts($0).hasUpdate && facts($0).actionText != nil }.map { ($0, info($0)) }
    }

    /// When the apps were last looked at, in words.
    var lastCheckText: String {
        let saved = library.releases.values.compactMap(\.lastChecked).max()
        guard let last = library.lastCheck.map { Timestamp($0) } ?? saved else { return "Not checked yet" }
        return "Last checked " + last.friendlyAgo
    }

    // MARK: panels

    static func short(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }

    private static func holdsSomething(_ folder: URL) async -> Bool {
        await Task.detached { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).contains { $0 != ".DS_Store" } }.value
    }

    private static func folderPanel(_ message: String, _ start: URL?) async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true; panel.allowsMultipleSelection = false
        panel.message = message; panel.prompt = "Choose"; panel.directoryURL = start
        return await panel.begin() == .OK ? panel.url : nil
    }

    private static func appPanel(_ message: String) async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false; panel.allowedContentTypes = [.applicationBundle]
        panel.message = message; panel.prompt = "Choose"; panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        return await panel.begin() == .OK ? panel.url : nil
    }
}
