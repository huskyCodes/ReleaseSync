import Foundation
import ReleaseSyncKit

/// Installer packages (.pkg) are handed to macOS Installer, which takes the person through it and asks for their password when it needs to.
/// Afterwards ReleaseSync looks at what macOS noted down about it, to find the app it put on this Mac.
extension MacInstaller {
    static func packageNeedsPerson(_ r: Request) -> String { "\(r.title) comes as an installer package, which needs you. Open ReleaseSync and update it yourself." }

    func installPackage(_ package: URL, sha: String, checked: Assessment, _ job: Job) async throws -> InstallResult {
        let r = job.request
        if r.unattended { throw InstallError.needsPerson(Self.packageNeedsPerson(r)) }
        var a = checked
        a.subject = .package
        if job.settings.verify {
            job.progress(InstallProgress(fraction: 0.9, text: "Checking the package…"))
            let sign = try await runner.run("/usr/sbin/pkgutil", ["--check-signature", package.path], timeout: 120)
            (a.signature, a.signer) = Assessment.package(exitStatus: sign.status, output: sign.combined)
            let gatekeeper = try await runner.run("/usr/sbin/spctl", ["--assess", "--type", "install", "--verbose=4", package.path], timeout: 120)
            let verdict = Assessment.gatekeeper(exitStatus: gatekeeper.status, output: gatekeeper.combined)
            a.gatekeeperAccepts = verdict.accepts; a.notarized = verdict.notarized
        }
        var findings: [String] = []
        switch a.verdict(trustUnsigned: r.trustUnsigned) {
        case .blocked(let why): throw InstallError.blocked(why)
        case .confirm(let list): findings = list
        case .ok: break
        }
        // always asked: the installer takes over from here, and can put things anywhere on this Mac
        job.progress(InstallProgress(fraction: 0.9, text: "Waiting for your answer…"))
        guard await job.ask(.package(findings)) != .no else { throw InstallError.cancelled }
        if let record = job.record, record.isSource != true, record.hasPlace {
            _ = try await close([URL(fileURLWithPath: record.bundlePath, isDirectory: true)], title: r.title, unattended: false, canReopen: false, ask: job.ask, progress: job.progress, undone: "updated")
        }
        let listed = try await runner.run("/usr/sbin/pkgutil", ["--payload-files", package.path], timeout: 120)
        let names = Set(listed.status == 0 ? Self.apps(in: listed.output).map { ($0 as NSString).lastPathComponent } : [])
        let places = [job.paths.applications, basePaths.applications, job.paths.ownApplications]
        func seen() -> [String: Date] {
            var out: [String: Date] = [:]
            for app in places.flatMap({ place in names.map { place.appendingPathComponent($0, isDirectory: true) } }) {
                if let d = (try? fm.attributesOfItem(atPath: app.appendingPathComponent("Contents/Info.plist").path))?[.modificationDate] as? Date { out[app.path] = d }
            }
            return out
        }

        // the installer keeps reading the file while it is open, also after a cancel here, so it gets a folder that only goes once it has closed
        let folder = job.paths.scratch.appendingPathComponent(UUID().uuidString, isDirectory: true), file = folder.appendingPathComponent(InstallPlanner.safeName(package.lastPathComponent))
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.copyItem(at: package, to: file)
        if job.settings.markDownloaded { Self.markDownloaded(file) }
        let before = seen(), start = Date().addingTimeInterval(-2)
        job.progress(InstallProgress(fraction: nil, text: "Finish it in macOS Installer…"))
        let opened = try await runner.run("/usr/bin/open", ["-n", "-W", "-a", "Installer", file.path], timeout: 4 * 3600)
        guard opened.status == 0 else { throw InstallError.failed("macOS couldn't open the installer" + opened.problem) }
        try? fm.removeItem(at: folder)

        job.progress(InstallProgress(fraction: nil, text: "Looking for what was installed…"))
        var (found, noted) = await installed(since: start, names: names)
        if found.isEmpty { found = seen().filter { before[$0.key] != $0.value }.map { URL(fileURLWithPath: $0.key, isDirectory: true) } }
        let byName = Dictionary(found.map { ($0.lastPathComponent, $0) }, uniquingKeysWith: { a, _ in a })
        let app = InstallPlanner.chooseApp(from: Array(byName.keys), repo: r.repo, displayName: r.displayName).flatMap { byName[$0] }
        guard app != nil || noted else {
            return InstallResult(assessment: a, handedOff: "ReleaseSync couldn't see that the installer for \(r.title) put an app on this Mac. If you finished it, use “Show where it is” on \(r.title) so ReleaseSync can keep it up to date.")
        }
        let now = app.map(Self.read)
        let record = InstallRecord(key: r.key, version: r.tag, bundlePath: app?.path ?? "", bundleId: now?.id, bundleVersion: now?.version, installedAt: .now(), assetName: r.asset.name,
                                   sha256: sha, signer: a.signer, notarized: job.settings.verify ? a.notarized : nil, verifyNote: a.summary)
        var result = InstallResult(record: record, assessment: a)
        if app == nil { result.handedOff = "The installer for \(r.title) finished, but it didn't put an app in place that ReleaseSync can open." }
        do { try await store.set(record) } catch { result.warning = "ReleaseSync couldn't save its list of installed apps: \(error.localizedDescription)" }
        return result
    }

    /// The outermost apps in a list of files, like "./Applications/Foo.app".
    static func apps(in list: String) -> [String] {
        var out: [String] = []
        for line in list.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "/").filter { $0 != "." }
            guard !parts.contains(".."), let i = parts.firstIndex(where: { $0.lowercased().hasSuffix(".app") }) else { continue }
            let path = parts[...i].joined(separator: "/")
            if out.last != path { out.append(path) }
        }
        return Array(Set(out)).sorted()
    }

    /// What macOS noted as installed since `start`: the apps of those packages, limited to the names our package holds (another installer can be
    /// running at the same time), and whether there was any such note at all.
    private func installed(since start: Date, names: Set<String>) async -> (apps: [URL], noted: Bool) {
        var apps: [URL] = [], noted = false
        let recent = ((try? fm.contentsOfDirectory(at: basePaths.receipts, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.pathExtension == "plist" && ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) >= start }
        for receipt in recent {
            let id = receipt.deletingPathExtension().lastPathComponent
            guard !id.hasPrefix("com.apple."), let info = try? await runner.run("/usr/sbin/pkgutil", ["--pkg-info-plist", id], timeout: 30), info.status == 0, let about = Self.plist(info.output),
                  let files = try? await runner.run("/usr/sbin/pkgutil", ["--files", id], timeout: 60), files.status == 0 else { continue }
            let base = URL(fileURLWithPath: about["volume"] as? String ?? "/", isDirectory: true).appendingPathComponent(about["install-location"] as? String ?? "", isDirectory: true)
            let here = Self.apps(in: files.output).map { base.appendingPathComponent($0, isDirectory: true).standardizedFileURL }.filter { names.contains($0.lastPathComponent) }
            // a package without any app in it (a command-line tool, a driver) counts when macOS noted just this one
            if !here.isEmpty || (names.isEmpty && recent.count == 1) { noted = true }
            apps += here.filter { Self.infoPlist($0) != nil }
        }
        return (apps, noted)
    }
}
