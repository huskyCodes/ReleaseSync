import Darwin
import Foundation
import ReleaseSyncKit

/// Putting apps in place, keeping the version that was replaced, and moving and removing them. Nothing here leaves an app half there: files are
/// copied next to where they go first, put in place by a rename, and put back when something fails.
extension MacInstaller {
    // MARK: putting in place

    /// Puts `staged` at `final` and takes `old` out of the way, into the staging folder. Returns what was taken out. On failure everything is as it was.
    func swap(_ staged: URL, to final: URL, replacing old: [URL], staging: URL, title: String) throws -> [URL] {
        let holder = staging.appendingPathComponent("replaced", isDirectory: true)
        var aside: [(from: URL, to: URL)] = []
        func putBack() { for a in aside.reversed() { try? fm.moveItem(at: a.to, to: a.from) } }
        do {
            if !old.isEmpty { try fm.createDirectory(at: holder, withIntermediateDirectories: true) }
            for app in old where !Self.same(app, final) {      // the installed copy had another name, maybe even another folder
                let to = holder.appendingPathComponent(app.lastPathComponent)
                try fm.moveItem(at: app, to: to); aside.append((app, to))
            }
            guard fm.fileExists(atPath: final.path) else { try fm.moveItem(at: staged, to: final); return aside.map(\.to) }
            let to = holder.appendingPathComponent(final.lastPathComponent)
            // both change places in one step, so there is never a moment without the app; a disk that can't do that gets two
            if renamex_np(staged.path, final.path, UInt32(RENAME_SWAP)) == 0 {
                do { try fm.moveItem(at: staged, to: to) } catch { renamex_np(staged.path, final.path, UInt32(RENAME_SWAP)); throw error }
                return aside.map(\.to) + [to]
            }
            try fm.moveItem(at: final, to: to); aside.append((final, to))
            try fm.moveItem(at: staged, to: final)
            return aside.map(\.to)
        } catch {
            putBack()
            throw InstallError.failed(Self.placeProblem(error, title: title))
        }
    }

    /// macOS refuses changes to other developers' apps until the person allows it, and says only "Operation not permitted".
    static func placeProblem(_ error: Error, title: String) -> String {
        var e = error as NSError
        while let inner = e.userInfo[NSUnderlyingErrorKey] as? NSError { e = inner }
        if e.domain == NSPOSIXErrorDomain && e.code == Int(EPERM) {
            return "macOS wouldn't let ReleaseSync change \(title). Allow ReleaseSync in System Settings, Privacy & Security, App Management, then try again."
        }
        if e.domain == NSPOSIXErrorDomain && e.code == Int(EACCES) { return "macOS wouldn't let ReleaseSync change \(title). It may have been installed by an administrator." }
        return "\(title) couldn't be put in place, so nothing was changed: \(error.localizedDescription)"
    }

    // MARK: earlier versions

    /// An earlier version kept on this Mac: the app (or folder of source code), and what is known about it.
    struct Kept: Sendable, Equatable { var item: URL; var info: BackupInfo }

    private func backupFolder(_ key: String) -> URL { basePaths.backups.appendingPathComponent(InstallPlanner.safeName(key), isDirectory: true) }

    /// Earlier versions kept for an app, newest first.
    func backups(for key: String) -> [Kept] {
        let folder = backupFolder(key)
        return ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).compactMap { name -> Kept? in
            let box = folder.appendingPathComponent(name, isDirectory: true)
            guard let item = ((try? fm.contentsOfDirectory(atPath: box.path)) ?? []).first(where: { $0 != "backup.json" && !$0.hasPrefix(".") }).map({ box.appendingPathComponent($0, isDirectory: true) }) else { return nil }
            if let data = try? Data(contentsOf: box.appendingPathComponent("backup.json")), let info = try? JSONDecoder().decode(BackupInfo.self, from: data) {
                return info.key == key ? Kept(item: item, info: info) : nil
            }
            // one made by an earlier ReleaseSync: "1.0-1760000000"
            guard let dash = name.lastIndex(of: "-"), let seconds = Double(name[name.index(after: dash)...]), item.pathExtension.lowercased() == "app" else { return nil }
            return Kept(item: item, info: BackupInfo(key: key, version: String(name[..<dash]), created: Timestamp(Date(timeIntervalSince1970: seconds)), folder: "", assetName: ""))
        }.sorted { $0.info.created > $1.info.created }
    }

    /// Keeps what was replaced, so it can be put back, and lets go of the oldest ones. Returns false when it couldn't be kept (it is in the Trash then).
    func keepAside(_ apps: [URL], key: String, record: InstallRecord?, keep: Int) -> Bool {
        var kept = true
        for app in apps {
            // a copy ReleaseSync didn't put there belongs to the person: never thrown away for good
            let mine = record.map { ($0.bundlePath as NSString).lastPathComponent == app.lastPathComponent } ?? false
            if keep == 0 { if mine { try? fm.removeItem(at: app) } else { try? trash(app) }; continue }
            do { _ = try store(app, key: key, version: (mine ? record?.version : nil), assetName: record?.assetName ?? "", from: record.map { ($0.bundlePath as NSString).deletingLastPathComponent } ?? "") }
            catch { kept = false; try? trash(app) }
        }
        prune(key, keep: keep)
        return kept
    }

    /// Moves something into the kept versions of an app.
    func store(_ item: URL, key: String, version: String?, assetName: String, from folder: String, files: [String]? = nil) throws -> URL {
        let seen = files == nil ? Self.read(item).version : nil, now = Timestamp.now()
        let name = InstallPlanner.safeName(seen ?? version ?? "previous") + "-" + String(Int(Date().timeIntervalSince1970)) + "-" + UUID().uuidString.prefix(4)
        let box = backupFolder(key).appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: box, withIntermediateDirectories: true)
        do {
            try JSONEncoder().encode(BackupInfo(key: key, version: version ?? seen ?? "an earlier version", created: now, folder: folder, assetName: assetName, files: files)).write(to: box.appendingPathComponent("backup.json"))
            try fm.moveItem(at: item, to: box.appendingPathComponent(item.lastPathComponent))
        } catch { if fm.fileExists(atPath: item.path) { try? fm.removeItem(at: box) }; throw error }
        return box
    }

    func prune(_ key: String, keep: Int) {
        for old in backups(for: key).dropFirst(keep) { try? fm.removeItem(at: old.item.deletingLastPathComponent()) }
    }

    /// Puts an earlier version (the one in the folder `box`) back where the app is (or was). The version it replaces is kept in its place.
    func restore(_ box: URL, key: String, title: String, progress: @escaping ReportProgress, ask: @escaping AskPerson) async throws -> InstallRecord {
        guard let kept = backups(for: key).first(where: { Self.same($0.item.deletingLastPathComponent(), box) }) else { throw InstallError.failed("That earlier version isn't on this Mac any more.") }
        let record = await store.record(for: key), keep = max(await settings().backupsKept, 1)
        if let files = kept.info.files { return try await restoreSource(kept, files: files, record: record, keep: keep, title: title, progress: progress) }

        let installed = record.flatMap { $0.hasPlace && $0.isSource != true && fm.fileExists(atPath: $0.bundlePath) ? URL(fileURLWithPath: $0.bundlePath, isDirectory: true) : nil }
        if let installed, Self.belongsToAdministrator(installed) { throw InstallError.failed(Self.administratorProblem(installed, "replace")) }
        let chosen = await settings().applicationsFolder
        let folder = [installed?.deletingLastPathComponent(), kept.info.folder.isEmpty ? nil : URL(fileURLWithPath: kept.info.folder, isDirectory: true), chosen, basePaths.applications, basePaths.ownApplications]
            .compactMap { $0 }.first { fm.isWritableFile(atPath: $0.path) }
        guard let folder else { throw InstallError.failed("ReleaseSync can't write to the Applications folder.") }
        let final = folder.appendingPathComponent(kept.item.lastPathComponent, isDirectory: true)
        try await checkPlace(final, for: key, incoming: Self.read(kept.item).id)
        var old = installed.map { [$0] } ?? []
        if fm.fileExists(atPath: final.path), !old.contains(where: { Self.same($0, final) }) { old.append(final) }
        _ = try await close(old, title: title, unattended: false, canReopen: false, ask: ask, progress: progress, undone: "restored")
        progress(InstallProgress(fraction: nil, text: "Putting \(kept.info.version) back…", canCancel: false))
        return try await Self.unbroken { [self, old] in
            try needSpace(Self.size(of: kept.item), at: folder)
            let staging = try makeStaging(in: folder)
            defer { finishStaging(staging) }
            let staged = staging.appendingPathComponent(kept.item.lastPathComponent, isDirectory: true)
            try fm.copyItem(at: kept.item, to: staged)
            let aside = try swap(staged, to: final, replacing: old, staging: staging, title: title)
            try? fm.removeItem(at: kept.item.deletingLastPathComponent())      // it is installed now; the one it replaced takes its place
            _ = keepAside(aside, key: key, record: record, keep: keep)
            let now = Self.read(final)
            let restored = InstallRecord(key: key, version: kept.info.version, bundlePath: final.path, bundleId: now.id, bundleVersion: now.version, installedAt: .now(), assetName: kept.info.assetName)
            try? await store.set(restored)
            return restored
        }
    }

    // MARK: moving

    /// Why something can't move to a folder, in plain words, or nil.
    func moveProblem(_ item: URL, to folder: URL) -> String? {
        let from = item.resolvingSymlinksInPath(), to = folder.resolvingSymlinksInPath()
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: from.path) else { return "Its current folder can't be found." }
        if Self.same(from.deletingLastPathComponent(), to) { return "It's already in that folder." }
        if (to.path + "/").hasPrefix(from.path + "/") { return "That folder is inside its current folder. Choose a folder somewhere else." }
        guard fm.fileExists(atPath: to.path, isDirectory: &isFolder), isFolder.boolValue else { return "That folder can't be found." }
        if to.pathComponents.contains(where: { $0.lowercased().hasSuffix(".app") }) { return "That folder is inside another app. Choose a folder somewhere else." }
        if !fm.isWritableFile(atPath: to.path) { return "ReleaseSync can't write to that folder. Choose another one." }
        if (try? fm.attributesOfItem(atPath: to.appendingPathComponent(from.lastPathComponent).path)) != nil { return "That folder already has something called \(from.lastPathComponent)." }
        if Self.belongsToAdministrator(from) { return Self.administratorProblem(from, "move") }
        return nil
    }

    /// Moves an installed app (or a folder of source code) to another folder. On another disk it is copied and compared first, and the original
    /// only goes to the Trash once everything is safely in the new place.
    func move(_ record: InstallRecord, to folder: URL, title: String, progress: @escaping ReportProgress, ask: @escaping AskPerson) async throws -> InstallRecord {
        let item = URL(fileURLWithPath: record.bundlePath, isDirectory: true)
        if let problem = moveProblem(item, to: folder) { throw InstallError.failed(problem) }
        _ = try await close([item], title: title, unattended: false, canReopen: false, ask: ask, progress: progress, undone: "moved")
        // it may have taken a while to answer
        if let problem = moveProblem(item, to: folder) { throw InstallError.failed(problem) }
        progress(InstallProgress(fraction: nil, text: "Moving…"))
        let final = folder.resolvingSymlinksInPath().appendingPathComponent(item.lastPathComponent, isDirectory: true)
        var moved = record; moved.bundlePath = final.path
        let files = record.isSource == true ? manifest.files(record.key, in: item) : nil

        func volume(_ u: URL) -> Int? { (try? fm.attributesOfItem(atPath: u.path))?[.systemNumber] as? Int }
        if volume(item) == volume(folder) {
            return try await Self.unbroken { [self, moved] in
                do { try fm.moveItem(at: item, to: final) } catch { throw InstallError.failed(Self.placeProblem(error, title: title)) }
                return await finish(moved, files: files)
            }
        }
        try needSpace(Self.size(of: item), at: folder)
        let staging = try makeStaging(in: folder)
        defer { finishStaging(staging) }
        let staged = staging.appendingPathComponent(item.lastPathComponent, isDirectory: true)
        do {
            let copy = try await runner.run("/usr/bin/ditto", [item.path, staged.path], timeout: 3600)
            guard copy.status == 0 else { throw InstallError.failed("Copying it failed" + copy.problem) }
            guard try Self.identical(item, staged) else { throw InstallError.failed("It didn't copy correctly, so it wasn't moved.") }
        } catch is CancellationError { throw InstallError.cancelled }
        progress(InstallProgress(fraction: nil, text: "Moving…", canCancel: false))
        return try await Self.unbroken { [self, moved] in
            do { try fm.moveItem(at: staged, to: final) } catch { throw InstallError.failed(Self.placeProblem(error, title: title)) }
            do { try trash(item) } catch {
                try? fm.removeItem(at: final)      // only the copy just made: the app is still where it was
                throw InstallError.failed("macOS wouldn't let ReleaseSync take \(item.lastPathComponent) out of its old folder, so it wasn't moved.")
            }
            return await finish(moved, files: files)
        }
    }

    private func finish(_ moved: InstallRecord, files: [String]?) async -> InstallRecord {
        if let files { try? manifest.save(moved.key, folder: URL(fileURLWithPath: moved.bundlePath, isDirectory: true), files: files) }
        try? await store.set(moved)
        return moved
    }

    /// Whether two folders hold the same files, folders and links, with the same contents.
    static func identical(_ a: URL, _ b: URL) throws -> Bool {
        let fm = FileManager.default
        guard let one = fm.enumerator(atPath: a.path), let two = fm.enumerator(atPath: b.path) else { return false }
        let names = one.compactMap { $0 as? String }
        guard Set(names) == Set(two.compactMap { $0 as? String }) else { return false }
        for name in names {
            try Task.checkCancellation()
            let x = a.appendingPathComponent(name).path, y = b.appendingPathComponent(name).path
            let type = try fm.attributesOfItem(atPath: x)[.type] as? FileAttributeType
            guard try fm.attributesOfItem(atPath: y)[.type] as? FileAttributeType == type else { return false }
            if type == .typeSymbolicLink { guard try fm.destinationOfSymbolicLink(atPath: x) == fm.destinationOfSymbolicLink(atPath: y) else { return false } }
            else if type == .typeRegular { guard fm.contentsEqual(atPath: x, andPath: y) else { return false } }
        }
        return true
    }

    // MARK: removing

    /// What removing left behind.
    struct Removal: Sendable, Equatable {
        /// The files weren't touched: ReleaseSync doesn't know where the app is, or which files in a folder are its own.
        var onlyForgotten = false
        var othersLeft = 0
        var failed = 0
    }

    /// Moves the app to the Trash (never deletes it outright). Its data and settings stay where they are. Of a folder of source code, only the files
    /// ReleaseSync put there go.
    func uninstall(_ record: InstallRecord, title: String, progress: @escaping ReportProgress = { _ in }, ask: @escaping AskPerson = { _ in .no }) async throws -> Removal {
        let item = URL(fileURLWithPath: record.bundlePath, isDirectory: true), name = item.lastPathComponent
        guard record.hasPlace, fm.fileExists(atPath: item.path) else { try await store.remove(record.key); return Removal(onlyForgotten: true) }
        var result = Removal()
        if record.isSource == true {
            guard let files = manifest.files(record.key, in: item) else { try await store.remove(record.key); return Removal(onlyForgotten: true) }
            result = try await Self.unbroken { [self] in try removeSource(files, in: item) }
            if result.failed == 0 { manifest.forget(record.key) }
        } else {
            guard item.pathExtension.lowercased() == "app" else { throw InstallError.failed("\(name) isn't an app, so ReleaseSync left it alone.") }
            if Self.belongsToAdministrator(item) { throw InstallError.failed(Self.administratorProblem(item, "remove")) }
            _ = try await close([item], title: title, unattended: false, canReopen: false, ask: ask, progress: progress, undone: "removed")
            progress(InstallProgress(fraction: nil, text: "Removing…", canCancel: false))
            do { try trash(item) } catch { throw InstallError.failed(Self.placeProblem(error, title: title)) }
        }
        try await store.remove(record.key)
        // downloads that were kept for it go too, as on Windows
        let downloads = (await settings().downloadsFolder ?? basePaths.downloads).appendingPathComponent(InstallPlanner.safeName(record.key), isDirectory: true)
        if fm.fileExists(atPath: downloads.path) { try? trash(downloads) }
        return result
    }

    /// Carries everything kept under an old key over to a new one.
    func rekey(from old: String, to new: String) async throws {
        try await store.rekey(from: old, to: new)
        manifest.rekey(from: old, to: new)
        for kept in backups(for: old) {
            let box = kept.item.deletingLastPathComponent(), to = backupFolder(new).appendingPathComponent(box.lastPathComponent, isDirectory: true)
            var info = kept.info; info.key = new
            try? fm.createDirectory(at: backupFolder(new), withIntermediateDirectories: true)
            if (try? fm.moveItem(at: box, to: to)) != nil { try? JSONEncoder().encode(info).write(to: to.appendingPathComponent("backup.json"), options: .atomic) }
        }
        rmdir(backupFolder(old).path)
    }

    // MARK: after a crash

    /// Clears away what an install that was cut off left behind: hidden folders next to apps, opened disk images, unpacked archives. Called once,
    /// when ReleaseSync starts. An app that was just being replaced is put back if its place is empty.
    func cleanUp(_ extraFolders: [URL] = []) async {
        for name in (try? fm.contentsOfDirectory(atPath: basePaths.mounts.path)) ?? [] { await eject(basePaths.mounts.appendingPathComponent(name, isDirectory: true)) }
        let chosen = await settings()
        try? fm.removeItem(at: basePaths.scratch)
        if let folder = chosen.downloadsFolder { try? fm.removeItem(at: folder.appendingPathComponent(Self.workingName, isDirectory: true)) }
        let records = await store.all().values.filter(\.hasPlace).map { URL(fileURLWithPath: $0.bundlePath).deletingLastPathComponent() }
        let folders = [basePaths.applications, basePaths.ownApplications, basePaths.source, chosen.applicationsFolder].compactMap { $0 } + records + extraFolders
        for folder in Set(folders.map { $0.standardizedFileURL }) {
            for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where name.range(of: Self.stagingName, options: .regularExpression) != nil && !isActive(name) {
                let staging = folder.appendingPathComponent(name, isDirectory: true), replaced = staging.appendingPathComponent("replaced", isDirectory: true)
                // only this person's own: someone else who uses this Mac may be installing something right now
                guard let about = try? fm.attributesOfItem(atPath: staging.path), about[.type] as? FileAttributeType == .typeDirectory, about[.ownerAccountID] as? Int == Int(getuid()) else { continue }
                for app in (try? fm.contentsOfDirectory(atPath: replaced.path)) ?? [] {
                    let from = replaced.appendingPathComponent(app), to = folder.appendingPathComponent(app)
                    if fm.fileExists(atPath: to.path) { try? trash(from) } else { try? fm.moveItem(at: from, to: to) }
                }
                finishStaging(staging)
            }
        }
    }
}
