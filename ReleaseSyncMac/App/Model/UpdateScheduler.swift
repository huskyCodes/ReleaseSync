import AppKit
import Observation
import ReleaseSyncKit

/// Checks for new versions on a schedule while ReleaseSync is running, tells the person once about each new version, and installs the updates
/// of apps they set to update themselves. Nothing runs when the app is closed (there is no background helper).
@MainActor
@Observable
final class UpdateScheduler {
    /// Something worth a notification. What it is about decides its buttons and what a click does.
    struct Notice: Equatable {
        enum Kind: String { case updates, installed, selfUpdate }
        let kind: Kind
        let title: String
        let body: String
    }

    /// Which keys have an update the person hasn't been told about yet, given what they were told before (`told`: key to the tag).
    static func announcements(waiting: [(key: String, tag: String)], told: [String: String]) -> [String] {
        waiting.filter { told[$0.key] != $0.tag }.map(\.key)
    }

    /// "One, Two, Three, Four and 2 more"
    static func names(_ all: [String]) -> String { all.prefix(4).joined(separator: ", ") + (all.count > 4 ? " and \(all.count - 4) more" : "") }

    let selfUpdate: SelfUpdate
    private let library: LibraryModel
    private let install: InstallModel
    private let prefs: ViewPrefs
    private let log: ActivityLog
    private let toasts: Toasts
    private let defaults: UserDefaults
    private var loop: Task<Void, Never>?
    private let startedAt = Date()
    private(set) var isUpdatingAll = false
    /// When the whole library was last looked at, also before this run.
    private(set) var lastCheck: Date?
    @ObservationIgnored private var lastBackupTry = Date.distantPast
    /// Why the last backup failed, until one works again.
    private(set) var backupProblem: String?
    /// Posts a notification. Does nothing until the app connects it (so tests never post one).
    @ObservationIgnored var notify: @MainActor (Notice) async -> Void = { _ in }

    init(library: LibraryModel, install: InstallModel, prefs: ViewPrefs, log: ActivityLog, toasts: Toasts? = nil, defaults: UserDefaults? = nil) {
        self.library = library; self.install = install; self.prefs = prefs; self.log = log; self.toasts = toasts ?? Toasts(); self.defaults = defaults ?? prefs.defaults
        selfUpdate = SelfUpdate(client: library.sourceClient)
        lastCheck = (self.defaults.object(forKey: "LastCheck") as? Double).map(Date.init(timeIntervalSince1970:))
        library.arrived = { [weak self] n in
            guard let self else { return }
            let text = "Sync added \(n) app\(n == 1 ? "" : "s") from your other devices"
            self.toasts.show(text, .success); self.log.add(text, .success)
            Task { await self.checkAndAnnounce() }
        }
    }

    /// The apps with a newer version waiting (hidden ones are left out), for the badges, the top bar and the menu bar.
    var waiting: [(app: SyncApp, facts: ReleaseFacts)] {
        library.apps.filter { !$0.hidden }.map { ($0, install.facts($0, library.releases[$0.key])) }.filter { $0.1.hasUpdate }
    }

    /// When the apps were last looked at, in words (the same answer as on the Updates page).
    var lastCheckText: String {
        let last = [lastCheck.map { Timestamp($0) }, library.releases.values.compactMap(\.lastChecked).max()].compactMap { $0 }.max()
        return last.map { "Last checked " + $0.friendlyAgo } ?? "Not checked yet"
    }

    /// What happens when the app opens: sync if that is on, look for new versions (if Settings says so), then keep to the schedule.
    func begin() async {
        guard !library.isDemo else { return }
        start()
        await library.sync()
        if prefs.checkOnStart { await checkAndAnnounce() }
        Task { await backUpIfDue() }
        await checkSelf()
    }

    /// Saves a backup in the chosen folder. Returns a problem in plain words, or nil.
    func backUp(now: Date = Date()) async -> String? {
        guard let doc = library.doc, !library.isDemo, !prefs.backupFolder.isEmpty else { return nil }
        let folder = URL(fileURLWithPath: prefs.backupFolder, isDirectory: true), keep = prefs.backupKeep == 0 ? Int.max : prefs.backupKeep
        let backup = LibraryBackup(library: doc, settings: ViewPrefs.forBackup(prefs.defaults))
        // a network folder can take its time to answer, so this is never done on the main thread
        do { try await Task.detached { _ = try BackupService.write(backup, to: folder, keep: keep, now: now) }.value }
        catch {
            backupProblem = "The last backup couldn't be saved: \(error.localizedDescription)"
            log.add("Couldn't save the backup: \(error.localizedDescription)", .warn)
            return backupProblem
        }
        prefs.lastBackup = now; backupProblem = nil
        log.add("Saved a backup of your library and settings", .success)
        return nil
    }

    /// Saves the scheduled backup when it is due. A folder that can't be reached is tried again an hour later.
    func backUpIfDue(now: Date = Date()) async {
        guard library.doc != nil, !library.isDemo, !prefs.backupFolder.isEmpty, prefs.backupEveryHours > 0 else { return }
        if let last = prefs.lastBackup, now.timeIntervalSince(last) < Double(prefs.backupEveryHours) * 3600 - 60 { return }
        guard abs(now.timeIntervalSince(lastBackupTry)) >= 3600 else { return }
        lastBackupTry = now
        let failedBefore = backupProblem != nil
        if let problem = await backUp(now: now), !failedBefore { toasts.show(problem, .warn) }      // said once, not every hour
    }

    /// Whether a scheduled check is due. Counted from the last check or from when ReleaseSync opened, whichever is later ("Check when ReleaseSync
    /// opens" is its own setting).
    func isCheckDue(now: Date = Date()) -> Bool {
        prefs.checkEveryMinutes > 0 && now.timeIntervalSince(max(lastCheck ?? .distantPast, startedAt)) >= Double(prefs.checkEveryMinutes) * 60 - 30
    }

    func start() {
        loop?.cancel()
        loop = Task { [weak self] in
            var round = 0
            while !Task.isCancelled {
                // looked at every minute rather than slept through, so a new interval in Settings or a Mac waking up counts straight away
                try? await Task.sleep(for: .seconds(60))
                guard let self, !Task.isCancelled else { return }
                round += 1
                Task { await self.backUpIfDue() }      // on its own: a slow folder must not hold up the checks
                if round % 60 == 0 { await self.checkSelf() }
                if self.isCheckDue() { await self.library.sync(); await self.checkAndAnnounce() } else { await self.library.syncIfOthersMayHaveChanged(minutes: round) }
            }
        }
    }

    func stop() { loop?.cancel() }

    /// A check the person asked for (the top bar, ⌘R, the menu bar): brings the library up to date, looks at every app, and says how it went.
    func checkNow() async {
        guard !library.isDemo else { toasts.show("This is a demo, so nothing is looked up.", .info); return }
        guard library.phase == .loaded, !library.isChecking, !library.isBusy else { return }
        await syncNow(library, toasts, quiet: true)
        guard !library.apps.isEmpty else { toasts.show("Add something to your library first", .info); return }
        await checkAndAnnounce(manual: true)
        await checkSelf()
    }

    /// One round: look for new releases, then tell the person and update what they asked to be updated.
    func checkAndAnnounce(manual: Bool = false) async {
        guard library.phase == .loaded, !library.isChecking, !library.isDemo, !library.apps.isEmpty else { return }
        guard let summary = await library.checkForUpdates(manual: manual) else { return }
        await install.reconcile(releases: library.releases)
        if !summary.cancelled { lastCheck = Date(); defaults.set(lastCheck!.timeIntervalSince1970, forKey: "LastCheck") }
        let found = waiting, updates = "\(found.count) update\(found.count == 1 ? "" : "s") available"
        log.add("Checked \(summary.checked) app\(summary.checked == 1 ? "" : "s")  ·  \(updates)", .info)
        if summary.stoppedEarly { log.add("Update check stopped: \(summary.firstError ?? "GitHub's limit was reached")", .warn) }
        if manual {
            if summary.cancelled { toasts.show("Stopped checking", .info) }
            else if summary.stoppedEarly, let why = summary.firstError { toasts.show(why, .warn) }
            else if summary.failed > 0 { toasts.show("\(summary.failed) app\(summary.failed == 1 ? "" : "s") couldn't be checked: \(summary.firstError ?? "")", .warn) }
            else { toasts.show(found.isEmpty ? "Everything is up to date" : updates, found.isEmpty ? .success : .info) }
        }
        if summary.cancelled { return }

        // apps set to update themselves
        let auto = found.filter { ($0.app.autoUpdate || prefs.installUpdatesAutomatically) && $0.facts.macAsset != nil }
        if !auto.isEmpty {
            log.add("Updating \(auto.count) app\(auto.count == 1 ? "" : "s") automatically", .info)
            for (app, f) in auto { await install.install(app, info: f.info, unattended: true) }
        }

        // once per new version; with notifications off the versions stay "untold", so turning them on later still says what is waiting
        guard prefs.notifyOfUpdates else { return }
        let still = waiting, left = Set(still.map(\.app.key))
        let installed = auto.filter { !left.contains($0.app.key) }.map(\.app.title)
        if !installed.isEmpty { await notify(Notice(kind: .installed, title: installed.count == 1 ? "App updated" : "\(installed.count) apps updated", body: Self.names(installed))) }
        var told = (defaults.dictionary(forKey: "UpdatesTold") as? [String: String]) ?? [:]
        let fresh = Set(Self.announcements(waiting: still.map { ($0.app.key, $0.facts.latestTag) }, told: told))
        guard !fresh.isEmpty else { return }
        for (app, f) in still where fresh.contains(app.key) { told[app.key] = f.latestTag }
        defaults.set(told, forKey: "UpdatesTold")
        // somebody who pressed the button and is looking at the window has just read the answer there
        guard !(manual && NSApp.isActive) else { return }
        let names = still.filter { fresh.contains($0.app.key) }.map(\.app.title)
        await notify(Notice(kind: .updates, title: names.count == 1 ? "Update available" : "\(names.count) updates available", body: Self.names(names)))
    }

    /// Updates every app that has a newer version, and says how it went.
    func updateAll() async {
        guard !isUpdatingAll else { return }
        guard !library.isDemo else { toasts.show("This is a demo, so nothing is installed.", .info); return }
        let todo = waiting.filter { $0.facts.actionText != nil }
        guard !todo.isEmpty else { toasts.show("No updates to install", .info); return }
        isUpdatingAll = true
        defer { isUpdatingAll = false }
        let summary = await install.updateAll(todo.map { ($0.app, $0.facts.info) })
        if let text = summary.text { toasts.show(text, summary.problems.isEmpty ? .success : .warn) }
    }

    /// Looks for a newer ReleaseSync, if Settings says so, and tells the person once per version.
    func checkSelf() async {
        guard prefs.checkSelf, !library.isDemo else { return }
        await selfUpdate.check(manual: false)
        guard let offer = selfUpdate.offer, prefs.notifyOfUpdates, defaults.string(forKey: "SelfUpdateTold") != offer.version else { return }
        defaults.set(offer.version, forKey: "SelfUpdateTold")
        await notify(Notice(kind: .selfUpdate, title: "ReleaseSync update available", body: "Version \(offer.version) is ready to download."))
    }
}
