import Foundation
import ReleaseSyncKit

/// Following a project's source code: the code of its newest commit is unpacked into a folder of its own. There is no app in it as far as
/// ReleaseSync is concerned, whatever the files are called; the person's own files in the folder are never touched.
extension MacInstaller {
    func installSource(_ archive: URL, sha: String, checked: Assessment, _ job: Job) async throws -> InstallResult {
        let r = job.request
        try await settle(checked, job)
        let root = try await unpack(archive, kind: .zip, job)
        // projects do keep odd links in their code; the ones that lead out of the folder are left out
        for link in Self.escapingLinks(in: root) { try? fm.removeItem(at: root.appendingPathComponent(link)) }
        // so macOS still asks before a script or program in there is opened, as it would for a download from a browser
        if job.settings.markDownloaded { for path in InstallManifest.list(root) { Self.markDownloaded(root.appendingPathComponent(path)) } }
        let target = sourceFolder(for: job)
        try needSpace(Self.size(of: root), at: target)
        try Task.checkCancellation()

        job.progress(InstallProgress(fraction: 0.96, text: "Putting the code in its folder…", canCancel: false))
        return try await Self.unbroken { [self] in
            let change = try place(root, in: target, key: r.key, record: job.record, keep: job.settings.backupsKept, title: r.title)
            let record = InstallRecord(key: r.key, version: r.tag, bundlePath: target.path, installedAt: .now(), assetName: r.asset.name, sha256: sha, isSource: true, verifyNote: checked.summary)
            var result = InstallResult(record: record, assessment: checked)
            if change.kept > 0 { result.warning = "\(change.kept) file\(change.kept == 1 ? "" : "s") of your own had the same name as the project's, so \(change.kept == 1 ? "it was" : "they were") left as \(change.kept == 1 ? "it is" : "they are")." }
            do { try await store.set(record) } catch { result.warning = "ReleaseSync couldn't save its list of installed apps: \(error.localizedDescription)" }
            return result
        }
    }

    /// Where the code goes: where it already is, the folder chosen for it, or its folder in "ReleaseSync Source".
    private func sourceFolder(for job: Job) -> URL {
        let r = job.request
        if let record = job.record, record.isSource == true, record.hasPlace { return URL(fileURLWithPath: record.bundlePath, isDirectory: true) }
        let name = InstallPlanner.sourceFolderName(r.repo)
        func isFree(_ folder: URL) -> Bool { ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).allSatisfy { $0 == ".DS_Store" } || manifest.files(r.key, in: folder) != nil }
        if let chosen = r.folder { return chosen }
        // two projects can have the same name
        let own = job.paths.source.appendingPathComponent(name, isDirectory: true)
        return isFree(own) ? own : job.paths.source.appendingPathComponent(InstallPlanner.sourceFolderName(r.repo + " (" + r.owner + ")"), isDirectory: true)
    }

    /// Brings the folder to the files in `root`, keeping a copy of the version that was there.
    private func place(_ root: URL, in target: URL, key: String, record: InstallRecord?, keep: Int, title: String) throws -> InstallManifest.Change {
        let before = basePaths.scratch.appendingPathComponent(UUID().uuidString, isDirectory: true).appendingPathComponent(target.lastPathComponent, isDirectory: true)
        defer { try? fm.removeItem(at: before.deletingLastPathComponent()) }
        let change: InstallManifest.Change
        do { change = try InstallManifest.apply(root, to: target, previous: manifest.files(key, in: target) ?? [], before: before) }
        catch { throw InstallError.failed("The files in \(target.lastPathComponent) couldn't be replaced, so nothing was changed: \(error.localizedDescription)") }
        try manifest.save(key, folder: target, files: change.files)
        if keep > 0, fm.fileExists(atPath: before.path) {
            _ = try? store(before, key: key, version: record?.version, assetName: record?.assetName ?? "", from: target.path, files: InstallManifest.list(before))
        }
        prune(key, keep: keep)
        return change
    }

    func restoreSource(_ kept: Kept, files: [String], record: InstallRecord?, keep: Int, title: String, progress: @escaping ReportProgress) async throws -> InstallRecord {
        progress(InstallProgress(fraction: nil, text: "Putting \(kept.info.version) back…", canCancel: false))
        let target = record.flatMap { $0.isSource == true && $0.hasPlace ? URL(fileURLWithPath: $0.bundlePath, isDirectory: true) : nil } ?? URL(fileURLWithPath: kept.info.folder, isDirectory: true)
        return try await Self.unbroken { [self] in
            // taken out of the kept versions first, so letting go of the oldest can't remove the one being put back
            let scratch = basePaths.scratch.appendingPathComponent(UUID().uuidString, isDirectory: true)
            defer { try? fm.removeItem(at: scratch) }
            let root = scratch.appendingPathComponent("code", isDirectory: true)
            try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
            try fm.copyItem(at: kept.item, to: root)
            _ = try place(root, in: target, key: kept.info.key, record: record, keep: keep + 1, title: title)
            try? fm.removeItem(at: kept.item.deletingLastPathComponent())
            prune(kept.info.key, keep: keep)
            let restored = InstallRecord(key: kept.info.key, version: kept.info.version, bundlePath: target.path, installedAt: .now(), assetName: kept.info.assetName, isSource: true)
            try? await store.set(restored)
            return restored
        }
    }

    /// Moves the listed files to the Trash, together in one folder, and leaves everything else. The folder goes too when nothing is left in it.
    func removeSource(_ files: [String], in folder: URL) throws -> Removal {
        let staging = try makeStaging(in: folder.deletingLastPathComponent())
        defer { finishStaging(staging) }
        let holder = staging.appendingPathComponent(folder.lastPathComponent, isDirectory: true)
        var result = Removal()
        result.failed = InstallManifest.takeOut(files, of: folder, into: holder)
        if fm.fileExists(atPath: holder.path) {
            do { try trash(holder) } catch {
                InstallManifest.takeOut(files, of: holder, into: folder)
                throw InstallError.failed("macOS wouldn't let ReleaseSync move the files in \(folder.lastPathComponent) to the Trash.")
            }
        }
        let left = InstallManifest.list(folder).filter { ($0 as NSString).lastPathComponent != ".DS_Store" }
        result.othersLeft = max(left.count - result.failed, 0)
        if left.isEmpty { try? fm.removeItem(at: folder.appendingPathComponent(".DS_Store")); rmdir(folder.path) }
        return result
    }
}
