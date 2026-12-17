import AppKit
import Foundation
import Observation
import ReleaseSyncKit

/// What is installed on this Mac and the installing, updating and removing that changes it. The installed list belongs to this Mac (it is not
/// part of the synced library).
@MainActor
@Observable
final class InstallModel {
    /// A question the person has to answer before something goes on.
    struct Question: Identifiable {
        let id = UUID()
        let key: String
        let appTitle: String
        let kind: InstallQuestion
        fileprivate let answer: CheckedContinuation<InstallAnswer, Never>
    }

    private(set) var records: [String: InstallRecord] = [:]
    /// Apps being installed, moved or removed right now, with how far along they are.
    private(set) var busy: [String: InstallProgress] = [:]
    /// The question on screen. Others wait their turn.
    private(set) var question: Question?
    let installer: MacInstaller
    private let log: ActivityLog
    private let toasts: Toasts
    private(set) var isDemo = false

    private var folders: [String: String] = [:]
    private var kept: [String: [Backup]] = [:]
    @ObservationIgnored private var lookingForBackups = Set<String>()
    @ObservationIgnored private var jobs: [String: (id: UUID, task: Task<Outcome, Never>)] = [:]
    @ObservationIgnored private var waiting: [Question] = []
    @ObservationIgnored private var folderSave: Task<Void, Never>?
    @ObservationIgnored private var cleaned = false
    /// Versions that couldn't be installed without a person, so they aren't downloaded again by themselves while ReleaseSync is open.
    @ObservationIgnored private var notAlone: [String: String] = [:]

    /// Saves "don't ask again" for an app in the library.
    @ObservationIgnored var trustUnsigned: (_ key: String) async -> Void = { _ in }
    /// Every file of one version of an app, as last seen (its checksums are among them).
    @ObservationIgnored var releaseFiles: (_ key: String, _ tag: String) -> [AssetInfo] = { _, _ in [] }
    @ObservationIgnored var showInFinder: ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }
    @ObservationIgnored var openItem: (URL) -> Void = { NSWorkspace.shared.open($0) }

    init(installer: MacInstaller = MacInstaller(), log: ActivityLog, toasts: Toasts) { self.installer = installer; self.log = log; self.toasts = toasts }

    /// Made-up installed apps for the demo. Nothing is installed, moved or saved, and the real list is never opened.
    init(showing records: [String: InstallRecord], log: ActivityLog, toasts: Toasts) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ReleaseSyncDemo-" + UUID().uuidString, isDirectory: true)
        func folder(_ name: String) -> URL { root.appendingPathComponent(name, isDirectory: true) }
        installer = MacInstaller(paths: InstallPaths(applications: folder("Applications"), backups: folder("Backups"), downloads: folder("Downloads")), store: InstallStore(url: root.appendingPathComponent("installs.json")))
        self.records = records; self.log = log; self.toasts = toasts; isDemo = true
    }

    // MARK: what is installed

    func load(releases: [String: AppRelease] = [:]) async {
        guard !isDemo else { return }
        records = await installer.store.all()
        folders = await installer.store.folders()
        if !cleaned {
            cleaned = true
            await installer.cleanUp(folders.values.map { URL(fileURLWithPath: $0, isDirectory: true) })
        }
        await reconcile(releases: releases)
    }

    private func save(_ record: InstallRecord) async {
        records[record.key] = record
        if !isDemo { try? await installer.store.set(record) }
    }
    private func forget(_ key: String) async {
        records[key] = nil
        if !isDemo { try? await installer.store.remove(key) }
    }

    /// Looks at the apps on disk: one that has been removed is forgotten, and one that updated itself is recorded at the version it has now.
    func reconcile(releases: [String: AppRelease]) async {
        guard !isDemo else { return }
        // apps on a disk that isn't connected right now are still installed
        let here = records.values.filter { $0.hasPlace && busy[$0.key] == nil }
        let seen = await Task.detached { here.map { ($0, Self.look(at: $0)) } }.value
        for (record, found) in seen where records[record.key] == record && busy[record.key] == nil {
            let name = ((record.bundlePath as NSString).lastPathComponent as NSString).deletingPathExtension
            switch found {
            case .diskAway: continue
            case .gone:
                await forget(record.key)
                log.add("\(name) is no longer on this Mac, so it is shown as not installed", .info)
            case .there(let version):
                guard record.isSource != true, let version else { continue }
                let tags = releases[record.key]?.releases.map(\.tag) ?? [], tag = VersionUtil.matchTag(version, in: tags)
                var updated = record
                updated.bundleVersion = version
                if version != record.bundleVersion {
                    updated.version = tag ?? version
                    log.add("\(name) was updated outside ReleaseSync, to \(updated.version)", .info)
                } else if record.version == version, let tag, tag != version { updated.version = tag }       // its releases weren't known yet when it was first seen
                if updated != record { await save(updated) }
            }
        }
    }

    private enum Found { case there(String?), gone, diskAway }
    nonisolated private static func look(at record: InstallRecord) -> Found {
        let fm = FileManager.default, parts = record.bundlePath.split(separator: "/")
        if fm.fileExists(atPath: record.bundlePath) { return .there(MacInstaller.read(URL(fileURLWithPath: record.bundlePath)).version) }
        return parts.first == "Volumes" && parts.count > 1 && !fm.fileExists(atPath: "/Volumes/" + parts[1]) ? .diskAway : .gone
    }

    func installedVersion(for key: String) -> String? { records[key]?.version }
    func progress(for key: String) -> InstallProgress? { busy[key] }
    func facts(_ app: SyncApp, _ info: AppRelease?) -> ReleaseFacts {
        let folder = app.trackSource ? (records[app.key].flatMap { $0.isSource == true ? $0.bundlePath : nil } ?? folders[app.key]).map { ($0 as NSString).abbreviatingWithTildeInPath } : nil
        return ReleaseFacts(app, info, installed: installedVersion(for: app.key), busy: busy[app.key]?.text, sourceFolder: folder)
    }

    // MARK: one thing at a time for each app

    /// How something ended, in words for the person. `nothing`: it has been said already, or there was nothing to do.
    private enum Outcome { case done, nothing, cancelled, skipped(String), failed(String) }

    /// Runs one piece of work for an app, with its progress shown, its questions asked, and `cancel` able to stop it. Nothing happens when the app is busy already.
    private func run(_ app: SyncApp, _ words: String, quiet: Bool = false, _ work: @escaping @MainActor (_ progress: @escaping ReportProgress, _ ask: @escaping AskPerson) async throws -> Outcome) async -> Outcome {
        let key = app.key, title = app.title
        guard busy[key] == nil else { return .nothing }
        if isDemo { toasts.show("This is a demo, so nothing on this Mac is changed.", .info); return .nothing }
        let id = UUID()
        busy[key] = InstallProgress(fraction: nil, text: words)
        let task = Task { @MainActor [weak self] () -> Outcome in
            do {
                return try await work({ p in Task { @MainActor in if self?.jobs[key]?.id == id { self?.busy[key] = p } } },
                                      { kind in await self?.ask(key, title, kind) ?? .no })
            } catch InstallError.cancelled { return .cancelled }
            catch is CancellationError { return .cancelled }
            catch InstallError.skipped(let why), InstallError.needsPerson(let why) { return .skipped(why) }
            catch { return .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription) }
        }
        jobs[key] = (id, task)
        let outcome = await task.value
        jobs[key] = nil; busy[key] = nil
        switch outcome {
        case .cancelled: report("Cancelled \(title)", .warn, toast: !quiet, toastKind: .info)
        case .skipped(let why): report("\(title): \(why)", .warn, toast: !quiet)
        case .failed(let why): report("\(title): \(why)", .error, toast: !quiet)
        case .done, .nothing: break
        }
        return outcome
    }

    /// Stops an install that is under way. Once files are being put in place it finishes instead, so nothing is ever left half done.
    func cancel(_ app: SyncApp) {
        guard let job = jobs[app.key], busy[app.key]?.canCancel != false else { return }
        busy[app.key] = InstallProgress(fraction: nil, text: "Cancelling…")
        job.task.cancel()
        for q in waiting where q.key == app.key { q.answer.resume(returning: .no) }
        waiting.removeAll { $0.key == app.key }
        if let q = question, q.key == app.key { answer(.no, to: q.id) }
    }

    // MARK: installing

    /// Installs (or updates to) `tag`, or the latest release. Errors become toasts and activity lines, never crashes.
    func install(_ app: SyncApp, info: AppRelease?, tag: String? = nil, unattended: Bool = false) async { _ = await perform(app, info: info, tag: tag, asset: nil, unattended: unattended, quiet: unattended) }

    /// Installs one particular download of a version (the person picked it), or the best one when `asset` is nil.
    func install(_ app: SyncApp, info: AppRelease?, tag: String, asset: AssetInfo?) async { _ = await perform(app, info: info, tag: tag, asset: asset, unattended: false, quiet: false) }

    /// Downloads and installs the installed version again.
    func reinstall(_ app: SyncApp, info: AppRelease?) async { _ = await perform(app, info: info, tag: installedVersion(for: app.key), asset: nil, unattended: false, quiet: false) }

    private func perform(_ app: SyncApp, info: AppRelease?, tag: String?, asset picked: AssetInfo?, unattended: Bool, quiet: Bool) async -> Outcome {
        guard busy[app.key] == nil else { return .nothing }
        guard let info, let target = tag ?? info.latestTag, !target.isEmpty else {
            return fail("\(app.title): its releases aren't known yet. Check it for updates first.", quiet)
        }
        // the latest version can be missing from the list of releases; its files are kept beside it
        let listed = info.releases.first { $0.tag == target }?.assets ?? []
        let files = listed.isEmpty && target == info.latestTag ? info.assets : listed
        guard let asset = picked ?? (app.trackSource ? files.first : MacAssets.pick(files, pattern: app.assetPattern)) else {
            return fail("\(app.title): there's \(app.trackSource ? "nothing to download" : "no download for the Mac") in \(target).", quiet)
        }
        guard !unattended || notAlone[app.key] != target else { return .nothing }
        let before = installedVersion(for: app.key), older = isOlder(target, app, info)
        let request = MacInstaller.Request(key: app.key, source: app.source, owner: app.owner, repo: app.repo, displayName: app.displayName, tag: target, asset: asset, siblings: files,
                                           trustUnsigned: app.trustUnsigned, trackSource: app.trackSource, unattended: unattended, folder: customFolder(for: app.key))
        return await run(app, "Starting…", quiet: quiet) { [self] progress, ask in
            log.add("\(older ? "Rolling back" : before != nil ? "Updating" : app.trackSource ? "Downloading the source code of" : "Installing") \(app.fullName) \(target) (\(asset.name))", .info)
            let result: InstallResult
            do {
                result = try await installer.install(request, progress: progress, ask: { [trustUnsigned] kind in
                    let answer = await ask(kind)
                    if case .findings(_, canTrust: true) = kind, answer == .yesAndMore { await trustUnsigned(request.key) }
                    return answer
                })
            } catch {
                switch error { case InstallError.needsPerson, InstallError.blocked: if unattended { notAlone[app.key] = target }; default: break }
                throw error
            }
            kept[app.key] = nil
            if let record = result.record {
                records[app.key] = record
                let checked = result.assessment
                report("\(app.title) is now at \(target)" + (checked.map { " (\($0.summary))" } ?? ""), checked?.signature == .unsigned ? .warn : .success, toast: !quiet,
                       toastText: "\(app.title) \(older ? "rolled back to" : before == target ? "reinstalled:" : before != nil ? "updated to" : app.trackSource ? "downloaded:" : "installed:") \(target)" + (checked?.checksumMatched == true ? "  ·  verified" : ""))
            }
            if let note = result.handedOff { report(note, .warn, toast: true) }
            if let warning = result.warning { report("\(app.title): \(warning)", .warn, toast: !quiet) }
            return result.record == nil ? .nothing : .done
        }
    }

    /// Whether installing `tag` would go back to an older version than the one that is here.
    func isOlder(_ tag: String, _ app: SyncApp, _ info: AppRelease?) -> Bool {
        guard !app.trackSource, let have = installedVersion(for: app.key), have != tag else { return false }
        return facts(app, info).isNewer(have, than: tag)
    }

    private func fail(_ text: String, _ quiet: Bool) -> Outcome { report(text, .warn, toast: !quiet); return .failed(text) }

    /// How updating everything went.
    struct UpdateSummary: Equatable {
        var updated: [String] = []
        /// The app and why, for the ones that didn't get their update.
        var problems: [String: String] = [:]
        var text: String? {
            let n = updated.count, names = problems.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            let done = n == 0 ? nil : n == 1 ? "Updated \(updated[0])." : "Updated \(n) apps."
            let left = names.isEmpty ? nil : names.count == 1 ? "\(names[0]) couldn't be updated: \(problems[names[0]]!)" : "\(names.count) couldn't be updated: \(names.prefix(3).joined(separator: ", "))\(names.count > 3 ? " and more" : ""). Activity says why."
            return [done, left].compactMap { $0 }.isEmpty ? nil : [done, left].compactMap { $0 }.joined(separator: " ")
        }
    }

    /// Updates every app that has one waiting, up to three at a time. What to say about it at the end is up to the caller (`UpdateSummary.text`).
    @discardableResult
    func updateAll(_ items: [(app: SyncApp, info: AppRelease?)]) async -> UpdateSummary {
        let todo = items.filter { let f = facts($0.app, $0.info); return f.hasUpdate && f.macAsset != nil && busy[$0.app.key] == nil }
        var summary = UpdateSummary()
        guard !todo.isEmpty else { return summary }
        if isDemo { toasts.show("This is a demo, so nothing on this Mac is changed.", .info); return summary }
        log.add("Updating \(todo.count) app\(todo.count == 1 ? "" : "s")", .info)
        await withTaskGroup(of: (String, Outcome).self) { group in
            var rest = todo.makeIterator()
            // the next one starts as soon as any of them is done, so a slow download doesn't hold up the others
            func next() { if let item = rest.next() { group.addTask { (item.app.title, await self.perform(item.app, info: item.info, tag: nil, asset: nil, unattended: false, quiet: true)) } } }
            for _ in 0..<3 { next() }
            while let (title, outcome) = await group.next() {
                switch outcome {
                case .done: summary.updated.append(title)
                case .failed(let why), .skipped(let why): summary.problems[title] = why
                case .cancelled, .nothing: break
                }
                next()
            }
        }
        return summary
    }

    /// Downloads a file without installing it and shows it in Finder. `files` are all files of that version, when the library doesn't have them.
    func downloadOnly(_ app: SyncApp, tag: String, asset: AssetInfo, files: [AssetInfo]? = nil) async {
        let request = MacInstaller.Request(key: app.key, source: app.source, owner: app.owner, repo: app.repo, displayName: app.displayName, tag: tag, asset: asset, siblings: files ?? releaseFiles(app.key, tag))
        _ = await run(app, "Starting…") { [self] progress, _ in
            let saved = try await installer.download(request, progress: progress), name = saved.file.lastPathComponent
            report("Saved \(name) to \(saved.file.deletingLastPathComponent().lastPathComponent)" + (saved.verified == true ? "  ·  verified" : ""), .success, toast: true)
            showInFinder([saved.file])
            return .done
        }
    }

    func uninstall(_ app: SyncApp) async {
        guard let record = records[app.key] else { return }
        _ = await run(app, "Removing…") { [self] progress, ask in
            let left = try await installer.uninstall(record, title: app.title, progress: progress, ask: ask)
            records[app.key] = nil
            if left.onlyForgotten { report("\(app.title) is shown as not installed. ReleaseSync didn't know which files were its own, so none were removed.", .info, toast: true) }
            else if record.isSource == true {
                let more = (left.othersLeft > 0 ? " Your own files in that folder are still there." : "") + (left.failed > 0 ? " \(left.failed) file\(left.failed == 1 ? "" : "s") couldn't be removed." : "")
                report("The source code of \(app.title) was moved to the Trash.\(more)", left.failed > 0 ? .warn : .success, toast: true)
            } else { report("\(app.title) was moved to the Trash. Its settings and data were left alone.", .success, toast: true, toastText: "\(app.title) was moved to the Trash") }
            return .done
        }
    }

    // MARK: earlier versions

    /// Earlier versions of an app kept on this Mac (made whenever one is replaced), newest first. `url` is the folder the copy is in.
    struct Backup: Identifiable, Equatable { let version: String; let date: Date; let url: URL; var id: URL { url } }

    /// What was last seen on disk, so a screen can ask as often as it likes; the first time it is looked up in the background.
    func backups(for app: SyncApp) -> [Backup] {
        if let known = kept[app.key] { return known }
        let key = app.key
        if !isDemo, lookingForBackups.insert(key).inserted {
            Task {
                let found = await Task.detached { [installer] in installer.backups(for: key) }.value
                lookingForBackups.remove(key)
                kept[key] = found.map { Backup(version: $0.info.version, date: $0.info.created.date, url: $0.item.deletingLastPathComponent()) }
            }
        }
        return []
    }

    /// Puts an earlier version back; the one it replaces is kept in its place.
    func restore(_ backup: Backup, of app: SyncApp) async {
        _ = await run(app, "Putting \(backup.version) back…") { [self] progress, ask in
            records[app.key] = try await installer.restore(backup.url, key: app.key, title: app.title, progress: progress, ask: ask)
            kept[app.key] = nil
            report("\(app.title) is back at \(backup.version)", .success, toast: true)
            return .done
        }
    }

    // MARK: where an app is

    /// Moves an installed app to another folder. It also goes there when it is installed again.
    func move(_ app: SyncApp, to folder: URL) async {
        guard let record = records[app.key], record.hasPlace else { return }
        _ = await run(app, "Moving…") { [self] progress, ask in
            let moved = try await installer.move(record, to: folder, title: app.title, progress: progress, ask: ask)
            records[app.key] = moved
            setCustomFolder(record.isSource == true ? URL(fileURLWithPath: moved.bundlePath, isDirectory: true) : folder, for: app.key)
            report("\(app.title) moved to \(folder.lastPathComponent)", .success, toast: true)
            return .done
        }
    }

    /// The person says this app is installed, at this version. Where it is stays known when it was.
    func markInstalled(_ app: SyncApp, version: String) async {
        guard busy[app.key] == nil else { return }
        if var record = records[app.key] {
            let path = record.bundlePath
            record.version = version
            if record.hasPlace, record.isSource != true { record.bundleVersion = await Task.detached { MacInstaller.read(URL(fileURLWithPath: path)).version }.value ?? record.bundleVersion }
            await save(record)
        } else { await save(InstallRecord(key: app.key, version: version, bundlePath: "", installedAt: .now(), assetName: "(marked as installed)")) }
        log.add("\(app.title) was marked as installed (\(version))", .info)
    }

    /// The person shows ReleaseSync where the app already is; its version is read from it.
    func locate(_ app: SyncApp, at url: URL, info: AppRelease?) async {
        guard busy[app.key] == nil else { return }
        guard !app.trackSource else { toasts.show("ReleaseSync follows the source code of \(app.title), so there's no app to point to.", .info); return }
        let place = url.resolvingSymlinksInPath()
        let read = await Task.detached { place.pathExtension.lowercased() == "app" && MacInstaller.infoPlist(place) != nil ? MacInstaller.read(place) : nil }.value
        guard let read else { toasts.show("\(url.lastPathComponent) isn't a Mac app. Choose the app itself.", .warn); return }
        if let other = records.values.first(where: { $0.key != app.key && $0.hasPlace && URL(fileURLWithPath: $0.bundlePath).resolvingSymlinksInPath() == place }) {
            toasts.show("That app already belongs to \(other.key.split(separator: ":").last.map(String.init) ?? "another app") in your library.", .warn); return
        }
        let version = VersionUtil.matchTag(read.version, in: info?.releases.map(\.tag) ?? []) ?? read.version ?? "unknown"
        await save(InstallRecord(key: app.key, version: version, bundlePath: place.path, bundleId: read.id, bundleVersion: read.version, installedAt: .now(), assetName: "(already on this Mac)"))
        report("\(app.title) \(version) is now kept up to date from here", .success, toast: true, toastText: "Found \(app.title) \(version)")
    }

    /// The app left the library, so its copy doesn't belong to an entry any more. (Its files stay.)
    func forgetRemoved(_ key: String) async {
        guard records[key] != nil, busy[key] == nil else { return }
        await forget(key)
    }

    /// Shows the app as not installed, leaving its files alone.
    func forgetInstall(_ app: SyncApp) async {
        guard records[app.key] != nil, busy[app.key] == nil else { return }
        await forget(app.key)
        report("\(app.title) is shown as not installed. Nothing was deleted.", .info, toast: true)
    }

    /// Where the app goes when it is installed, if the person chose its own folder (nil: the usual one). It belongs to this Mac.
    func customFolder(for key: String) -> URL? { folders[key].map { URL(fileURLWithPath: $0, isDirectory: true) } }
    func setCustomFolder(_ folder: URL?, for key: String) {
        guard folders[key] != folder?.path else { return }
        folders[key] = folder?.path
        guard !isDemo else { return }
        let now = folders, earlier = folderSave
        folderSave = Task { await earlier?.value; try? await installer.store.setFolders(now) }
    }

    /// Carries what is installed over to a new key, when an app is pointed at another repository.
    func rekey(from old: String, to new: String) async {
        if let job = jobs[old] { job.task.cancel(); _ = await job.task.value }
        if let folder = customFolder(for: old) { setCustomFolder(nil, for: old); setCustomFolder(folder, for: new) }
        if !isDemo { try? await installer.rekey(from: old, to: new) }
        kept[old] = nil; kept[new] = nil
        guard var record = records[old], records[new] == nil else { return }
        record.key = new
        records[old] = nil; records[new] = record
    }

    /// Whether Open does something: there is an app to open (or, when following source code, its folder).
    func canOpen(_ app: SyncApp) -> Bool { records[app.key].map { $0.hasPlace && FileManager.default.fileExists(atPath: $0.bundlePath) } ?? false }

    func reveal(_ app: SyncApp) {
        guard let record = records[app.key], record.hasPlace else { return }
        showInFinder([URL(fileURLWithPath: record.bundlePath)])
    }

    /// Opens the app; for source code its folder, which is never run even when its name looks like an app's.
    func open(_ app: SyncApp) {
        guard let record = records[app.key], record.hasPlace else { return }
        let url = URL(fileURLWithPath: record.bundlePath)
        if record.isSource == true, (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage != false { showInFinder([url]) } else { openItem(url) }
    }

    /// Starts tracking an app that is already on this Mac (found by the scan): its version is matched to the release it is, if it can be.
    func adopt(_ scanned: ScannedApp, as app: SyncApp, info: AppRelease?, quiet: Bool = false) async {
        let tags = info?.releases.map(\.tag) ?? []
        let version = VersionUtil.matchTag(scanned.version, in: tags) ?? scanned.version ?? "unknown"
        await save(InstallRecord(key: app.key, version: version, bundlePath: scanned.path, bundleId: scanned.bundleId, bundleVersion: scanned.version, installedAt: .now(), assetName: "(already on this Mac)"))
        log.add("\(app.title) was already on this Mac (\(version)), so ReleaseSync is keeping it up to date", .success)
        if !quiet { toasts.show("Tracking \(app.title) \(version)", .success) }
    }

    // MARK: questions and messages

    /// Asks, and waits for the answer. Two installs at once can both have a question: the second one waits until the first is answered.
    private func ask(_ key: String, _ title: String, _ kind: InstallQuestion) async -> InstallAnswer {
        guard !Task.isCancelled else { return .no }
        return await withCheckedContinuation { cont in
            let q = Question(key: key, appTitle: title, kind: kind, answer: cont)
            if question == nil && waiting.isEmpty { question = q } else { waiting.append(q) }
        }
    }

    /// Answers one particular question. An answer to one that is no longer open does nothing, so closing a window can't answer the next question.
    func answer(_ answer: InstallAnswer, to id: UUID) {
        guard let q = question, q.id == id else { return }
        question = nil
        q.answer.resume(returning: answer)
        // the window of this one closes first
        if !waiting.isEmpty { Task { try? await Task.sleep(for: .milliseconds(350)); if question == nil, !waiting.isEmpty { question = waiting.removeFirst() } } }
    }

    private func report(_ text: String, _ kind: ActivityLog.Entry.Kind, toast: Bool, toastText: String? = nil, toastKind: Toasts.Toast.Kind? = nil) {
        log.add(text, kind)
        guard toast else { return }
        toasts.show(toastText ?? text, toastKind ?? (kind == .error ? .error : (kind == .warn ? .warn : (kind == .success ? .success : .info))))
    }
}
