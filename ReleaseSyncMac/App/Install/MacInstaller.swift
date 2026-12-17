import AppKit
import CoreServices
import Foundation
import ReleaseSyncKit

struct InstallProgress: Sendable, Equatable {
    /// 0...1, or nil when it can't be measured.
    var fraction: Double?
    var text: String
    /// False once files are being swapped: from there it finishes rather than leaving something half done.
    var canCancel = true
}

enum InstallError: Error, LocalizedError, Equatable {
    case blocked(String)
    /// Not now: it can go on by itself later (the app is open, say).
    case skipped(String)
    /// Nobody was there to decide something; trying the same file again changes nothing.
    case needsPerson(String)
    case failed(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .blocked(let m), .skipped(let m), .needsPerson(let m), .failed(let m): return m
        case .cancelled: return "Cancelled."
        }
    }
}

/// Something only the person can decide while an app is being installed, moved or removed.
enum InstallQuestion: Sendable, Equatable {
    /// The checks found something. `canTrust`: it is only that the app isn't signed, so "don't ask again" may be offered.
    case findings([String], canTrust: Bool)
    /// The app has to be closed first. `canReopen`: it can be opened again afterwards.
    case quitApp(String, canReopen: Bool)
    /// The disk image only opens once its license is accepted.
    case license(String)
    /// An installer package, which macOS Installer takes over, with anything the checks found.
    case package([String])
}

enum InstallAnswer: Sendable {
    case no, yes
    /// Yes, with the extra the question offers: don't ask again for this app, or open the app again afterwards.
    case yesAndMore
}

typealias AskPerson = @Sendable (InstallQuestion) async -> InstallAnswer
typealias ReportProgress = @Sendable (InstallProgress) -> Void

struct InstallPaths: Sendable {
    /// Where new apps go (/Applications; ~/Applications when that isn't writable).
    var applications: URL
    /// Where the version being replaced is kept, so it can be put back.
    var backups: URL
    /// Where downloads are kept while they are used.
    var downloads: URL
    var ownApplications: URL
    /// Where source code goes, each project in its own folder.
    var source: URL
    /// The lists of files ReleaseSync put into folders of source code.
    var manifests: URL
    /// Where archives are unpacked, and where disk images appear while they are read.
    var scratch: URL
    var mounts: URL
    /// Where macOS notes which installer packages have been installed.
    var receipts: URL

    /// What isn't given goes next to the backups, so a test that names its own folders never touches the real ones.
    init(applications: URL, backups: URL, downloads: URL, ownApplications: URL? = nil, source: URL? = nil, manifests: URL? = nil, scratch: URL? = nil, mounts: URL? = nil, receipts: URL? = nil) {
        let base = backups.deletingLastPathComponent()
        func beside(_ name: String) -> URL { base.appendingPathComponent(name, isDirectory: true) }
        self.applications = applications; self.backups = backups; self.downloads = downloads
        self.ownApplications = ownApplications ?? beside("Own Applications"); self.source = source ?? beside("ReleaseSync Source"); self.manifests = manifests ?? beside("Source files")
        self.scratch = scratch ?? beside("Working"); self.mounts = mounts ?? beside("Disk images"); self.receipts = receipts ?? beside("Receipts")
    }

    static func standard() -> InstallPaths {
        let fm = FileManager.default, home = fm.homeDirectoryForCurrentUser
        let support = (fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory).appendingPathComponent("ReleaseSync", isDirectory: true)
        let caches = (fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory).appendingPathComponent("ReleaseSync", isDirectory: true)
        return InstallPaths(applications: URL(fileURLWithPath: "/Applications", isDirectory: true), backups: support.appendingPathComponent("Backups", isDirectory: true),
                            downloads: caches.appendingPathComponent("Downloads", isDirectory: true), ownApplications: home.appendingPathComponent("Applications", isDirectory: true),
                            source: home.appendingPathComponent("ReleaseSync Source", isDirectory: true), manifests: support.appendingPathComponent("Source files", isDirectory: true),
                            scratch: caches.appendingPathComponent("Working", isDirectory: true), mounts: caches.appendingPathComponent("Disk images", isDirectory: true),
                            receipts: URL(fileURLWithPath: "/var/db/receipts", isDirectory: true))
    }
}

/// What the person chose in Settings that changes how an install goes. Read at the start of each install.
struct InstallerSettings: Sendable {
    var applicationsFolder: URL?
    var downloadsFolder: URL?
    var keepDownloads = false
    var markDownloaded = true
    /// How many earlier versions of an app are kept when it is replaced.
    var backupsKept = 2
    /// Check the checksum and the signature. Off: the download is installed as it is, and the result says so.
    var verify = true
    /// The person's VirusTotal key, when they turned that check on.
    var virusTotalKey: String?
    /// Ask GitHub whether it has a record of where the file was built.
    var checkProvenance = true
}

struct InstallResult: Sendable {
    /// What was installed; nil when that couldn't be worked out (an installer package the person finished, or closed).
    var record: InstallRecord?
    var assessment: Assessment?
    /// Set when there is something the person should know about a package that was handed to macOS Installer.
    var handedOff: String?
    /// The app was installed, but something around it didn't work.
    var warning: String?
}

/// Downloads a release file, checks it, and puts the app on this Mac. macOS's own tools do the work (hdiutil, ditto, tar, codesign, spctl); nothing
/// goes through a shell, nothing is installed before it has been checked, and the version being replaced is kept so it can be put back.
/// Several installs can run at once: everything that belongs to one of them is in its `Job`.
final class MacInstaller: @unchecked Sendable {
    let basePaths: InstallPaths
    let store: InstallStore
    let manifest: InstallManifest
    let runner: ProcessRunning
    let downloader: Downloading
    let fm = FileManager.default

    // set up once, before anything is installed
    /// Settings read at the start of each install.
    var settings: @Sendable () async -> InstallerSettings = { InstallerSettings() }
    /// GitHub's build records for a file (owner, repository, SHA-256), as GitHub sends them.
    var buildRecords: @Sendable (String, String, String) async -> String? = { _, _, _ in nil }
    var processes: AppProcesses = SystemProcesses()
    /// How an app is thrown away (the Trash; tests use their own).
    var trash: @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    /// The ReleaseSync that is running, which must not be taken away under its own feet.
    var ownApp = Bundle.main.bundleURL
    /// How long an app gets to quit when asked.
    var quitPatience: TimeInterval = 10
    /// The free space where a folder is, or nil when that isn't known.
    var freeSpace: @Sendable (URL) -> Int64? = { MacInstaller.freeSpace(at: $0) }

    private let activeLock = NSLock()
    private var active: Set<String> = []

    init(paths: InstallPaths = .standard(), store: InstallStore = InstallStore(url: InstallStore.defaultURL()), runner: ProcessRunning = ProcessRunner(), downloader: Downloading = HTTPSDownloader()) {
        self.basePaths = paths; self.store = store; self.runner = runner; self.downloader = downloader; self.manifest = InstallManifest(store: paths.manifests)
    }

    struct Request: Sendable {
        var key: String
        var source = "github"
        var owner = ""
        var repo: String
        var displayName: String?
        var tag: String
        var asset: AssetInfo
        /// The release's other files (checksum files live among them).
        var siblings: [AssetInfo]
        var trustUnsigned = false
        /// The file is the project's source code, not an app.
        var trackSource = false
        /// Nobody is there to answer questions: anything that needs a person's say-so is skipped.
        var unattended = false
        /// The folder the person chose for this app. (One that is already installed is updated where it is.)
        var folder: URL?
        var title: String { displayName ?? repo }
    }

    /// Everything that belongs to one install, so two at the same time can't mix.
    struct Job: Sendable {
        let request: Request
        let settings: InstallerSettings
        let paths: InstallPaths
        /// What is installed now, if anything.
        let record: InstallRecord?
        /// A folder of its own for unpacking, gone afterwards.
        let scratch: URL
        let progress: ReportProgress
        let ask: AskPerson
    }

    // MARK: install

    func install(_ r: Request, progress: @escaping ReportProgress, ask: @escaping AskPerson) async throws -> InstallResult {
        let kind: MacAssets.Kind = r.trackSource ? .zip : MacAssets.kind(of: r.asset.name)
        guard kind != .unknown else { throw InstallError.failed("ReleaseSync can't install \(r.asset.name) on a Mac. It handles .dmg, .pkg, .zip and .tar.gz files.") }
        let chosen = await settings(), places = paths(chosen)
        let job = Job(request: r, settings: chosen, paths: places, record: await store.record(for: r.key), scratch: places.scratch.appendingPathComponent(UUID().uuidString, isDirectory: true), progress: progress, ask: ask)
        let file = job.scratch.appendingPathComponent("download", isDirectory: true).appendingPathComponent(InstallPlanner.safeName(r.asset.name))
        defer { try? fm.removeItem(at: job.scratch) }
        do {
            if kind != .pkg && !r.trackSource { _ = try folder(for: job) }      // a place that can't work is said before downloading, not after
            if r.unattended, !r.trackSource {
                // what would be skipped at the end is skipped now, so the same file isn't downloaded again at every check
                if kind == .pkg { throw InstallError.needsPerson(Self.packageNeedsPerson(r)) }
                if let record = job.record, record.isSource != true, record.hasPlace, !(await processes.running(in: URL(fileURLWithPath: record.bundlePath, isDirectory: true), bundleId: record.bundleId)).isEmpty {
                    throw InstallError.skipped("\(r.title) is running, so it wasn't updated. It will be updated after you close it.")
                }
            }
            progress(InstallProgress(fraction: 0, text: "Starting download…"))
            try await fetch(r.asset, to: file, share: 0.8, progress: progress)

            progress(InstallProgress(fraction: 0.82, text: chosen.verify ? "Checking the download…" : "Preparing…"))
            let (sha, checked) = try await check(file, job)
            let result: InstallResult
            switch kind {
            case _ where r.trackSource: result = try await installSource(file, sha: sha, checked: checked, job)
            case .pkg: result = try await installPackage(file, sha: sha, checked: checked, job)
            case .dmg: result = try await withDiskImage(file, checked: checked, job) { try await self.install($0, sha: sha, checked: checked, job) }
            default: result = try await install(try payload(in: try await unpack(file, kind: kind, job), job), sha: sha, checked: checked, job)
            }
            if chosen.keepDownloads { keepDownload(file, r, in: places) }
            return result
        } catch is CancellationError { throw InstallError.cancelled }
    }

    /// Keeps the downloaded file in the download folder, when Settings says so.
    private func keepDownload(_ file: URL, _ r: Request, in paths: InstallPaths) {
        let folder = paths.downloads.appendingPathComponent(InstallPlanner.safeName(r.key), isDirectory: true).appendingPathComponent(InstallPlanner.safeName(r.tag.isEmpty ? "latest" : r.tag), isDirectory: true)
        let to = folder.appendingPathComponent(file.lastPathComponent)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try? fm.removeItem(at: to)
        try? fm.moveItem(at: file, to: to)
    }

    private func install(_ found: Payload, sha: String, checked: Assessment, _ job: Job) async throws -> InstallResult {
        switch found {
        case .app(let app): return try await installApp(app, sha: sha, checked: checked, job)
        case .package(let package): return try await installPackage(package, sha: sha, checked: checked, job)
        }
    }

    private func paths(_ chosen: InstallerSettings) -> InstallPaths {
        var p = basePaths
        if let folder = chosen.applicationsFolder { p.applications = folder }
        if let folder = chosen.downloadsFolder { p.downloads = folder; p.scratch = folder.appendingPathComponent(Self.workingName, isDirectory: true) }
        return p
    }
    /// Where downloads are unpacked when the person chose a folder for them (it may be on a bigger disk).
    static let workingName = ".ReleaseSync working"

    // MARK: downloading and checking

    private func fetch(_ asset: AssetInfo, to file: URL, share: Double, progress: @escaping ReportProgress) async throws {
        guard let url = URL(string: asset.url) else { throw InstallError.failed("This download has no usable address.") }
        do { try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true) }
        catch { throw InstallError.failed("ReleaseSync can't write to the download folder. Choose another one in Settings.") }
        try needSpace(asset.size, at: file.deletingLastPathComponent())
        let start = Date()
        do {
            try await downloader.download(url, to: file, expectedSize: asset.size) { p in
                let total = p.total > 0 ? p.total : asset.size, seconds = Date().timeIntervalSince(start)
                var text = "Downloading \(Fmt.size(p.done))" + (total > 0 ? " of \(Fmt.size(total))" : "")
                if seconds > 0.5 { text += "  ·  \(Fmt.size(Int64(Double(p.done) / seconds)))/s" }
                progress(InstallProgress(fraction: total > 0 ? min(Double(p.done) / Double(total), 1) * share : nil, text: text))
            }
        } catch is CancellationError { throw CancellationError() }
        catch { throw InstallError.failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription) }
        try Task.checkCancellation()
    }

    /// The checks that only need the file: its checksum, GitHub's build record and VirusTotal. A wrong checksum stops everything.
    private func check(_ file: URL, _ job: Job) async throws -> (sha: String, Assessment) {
        let r = job.request, sha = try FileHash.sha256(of: file)
        var a = Assessment(signature: .notChecked, gatekeeperAccepts: false, notarized: false)
        a.subject = r.trackSource ? .source : .app
        if job.settings.verify {
            (a.checksumMatched, a.checksumSource) = await checksum(sha, asset: r.asset, siblings: r.siblings)
            if a.checksumMatched == false, case .blocked(let why) = a.verdict(trustUnsigned: true) { throw InstallError.blocked(why) }
        }
        if job.settings.checkProvenance, !r.trackSource, r.source == "github", !r.owner.isEmpty, let body = await buildRecords(r.owner, r.repo, sha) {
            a.provenance = Provenance.parse(body, owner: r.owner, repo: r.repo)
        }
        if let key = job.settings.virusTotalKey, !key.isEmpty { a.virusTotal = await downloader.virusTotal(sha256: sha, key: key) }
        try Task.checkCancellation()
        return (sha, a)
    }

    private func checksum(_ sha: String, asset: AssetInfo, siblings: [AssetInfo]) async -> (Bool?, String?) {
        if let expected = Checksums.published(by: asset) { return (expected.caseInsensitiveCompare(sha) == .orderedSame, "GitHub") }
        for file in Checksums.candidateFiles(for: asset, among: siblings) {
            guard let url = URL(string: file.url), let text = try? await downloader.text(url, maxBytes: 1_000_000),
                  let expected = Checksums.hash(in: text, for: asset.name, checksumFileName: file.name) else { continue }
            return (expected.caseInsensitiveCompare(sha) == .orderedSame, file.name)
        }
        return (nil, nil)
    }

    /// Asks when the checks found something worth a decision; throws when the answer is no, or when nobody is there to ask.
    func settle(_ a: Assessment, _ job: Job) async throws {
        switch a.verdict(trustUnsigned: job.request.trustUnsigned) {
        case .ok: return
        case .blocked(let why): throw InstallError.blocked(why)
        case .confirm(let findings):
            if job.request.unattended { throw InstallError.needsPerson("Skipped automatic install: " + findings.joined(separator: "; ") + ". Open ReleaseSync and update it yourself to review it.") }
            job.progress(InstallProgress(fraction: 0.94, text: "Waiting for your answer…"))
            guard await job.ask(.findings(findings, canTrust: a.seriousFindings.isEmpty)) != .no else { throw InstallError.cancelled }
        }
    }

    /// Downloads a file without installing it, checks it, and puts it in the Downloads folder (or the one chosen in Settings). Returns where it is
    /// and whether its checksum could be compared.
    func download(_ r: Request, progress: @escaping ReportProgress) async throws -> (file: URL, verified: Bool?) {
        let chosen = await settings()
        let scratch = paths(chosen).scratch.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: scratch) }
        let target = chosen.downloadsFolder ?? fm.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? basePaths.downloads
        let temporary = scratch.appendingPathComponent(InstallPlanner.safeName(r.asset.name))
        do {
            progress(InstallProgress(fraction: 0, text: "Starting download…"))
            try await fetch(r.asset, to: temporary, share: 1, progress: progress)
            var verified: Bool?
            if chosen.verify {
                progress(InstallProgress(fraction: nil, text: "Checking the download…"))
                verified = await checksum(try FileHash.sha256(of: temporary), asset: r.asset, siblings: r.siblings).0
                if verified == false { throw InstallError.blocked("Its checksum doesn't match the one the project published, so ReleaseSync deleted it.") }
            }
            try Task.checkCancellation()
            if chosen.markDownloaded { Self.markDownloaded(temporary) }
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            // a file that is already there stays, as in a browser
            let name = temporary.lastPathComponent as NSString
            var file = target.appendingPathComponent(name as String), n = 2
            while fm.fileExists(atPath: file.path) { file = target.appendingPathComponent(name.deletingPathExtension + " \(n)" + (name.pathExtension.isEmpty ? "" : "." + name.pathExtension)); n += 1 }
            try fm.moveItem(at: temporary, to: file)
            return (file, verified)
        } catch is CancellationError { throw InstallError.cancelled }
    }

    // MARK: opening what was downloaded

    /// What a disk image or archive holds that can be installed.
    enum Payload: Sendable { case app(URL), package(URL) }

    private func payload(in folder: URL, _ job: Job) throws -> Payload {
        let r = job.request
        // a link called "Foo.app" could point at any app on this Mac, so only real folders count
        func names(_ type: FileAttributeType) -> [String] {
            ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { (try? fm.attributesOfItem(atPath: folder.appendingPathComponent($0).path))?[.type] as? FileAttributeType == type }
        }
        if let app = InstallPlanner.chooseApp(from: names(.typeDirectory), repo: r.repo, displayName: r.displayName) { return .app(folder.appendingPathComponent(app)) }
        if let package = InstallPlanner.choosePackage(from: names(.typeRegular), repo: r.repo, displayName: r.displayName) { return .package(folder.appendingPathComponent(package)) }
        throw InstallError.failed("There's no app inside \(r.asset.name) for ReleaseSync to install.")
    }

    /// Unpacks an archive into the job's own folder, after reading its list of contents: one that reaches outside is never unpacked at all.
    func unpack(_ archive: URL, kind: MacAssets.Kind, _ job: Job) async throws -> URL {
        let name = job.request.asset.name
        job.progress(InstallProgress(fraction: 0.85, text: "Unpacking…"))
        let names = try await runner.run("/usr/bin/tar", ["-tf", archive.path], timeout: 600), long = try await runner.run("/usr/bin/tar", ["--numeric-owner", "-tvf", archive.path], timeout: 600)
        guard names.status == 0, long.status == 0 else { throw InstallError.failed("\(name) couldn't be unpacked" + (names.status != 0 ? names : long).problem) }
        guard let listing = ArchiveListing(names: names.output, long: long.output) else { throw InstallError.blocked("ReleaseSync couldn't read the list of files in \(name), so it didn't unpack it.") }
        if let problem = listing.problem(links: !job.request.trackSource) { throw InstallError.blocked(problem) }
        try needSpace(listing.totalSize, at: job.scratch)

        let out = job.scratch.appendingPathComponent("unpacked", isDirectory: true)
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let done = kind == .zip ? try await runner.run("/usr/bin/ditto", ["-x", "-k", archive.path, out.path], timeout: 900)      // ditto also restores what a Mac zip keeps beside the files
                                : try await runner.run("/usr/bin/tar", ["-xf", archive.path, "-C", out.path], timeout: 900)
        guard done.status == 0 else { throw InstallError.failed("\(name) couldn't be unpacked" + done.problem) }
        if !job.request.trackSource, !Self.escapingLinks(in: out).isEmpty { throw InstallError.blocked(ArchiveListing.linkProblem) }

        // most archives hold one folder with everything in it
        let top = ((try? fm.contentsOfDirectory(atPath: out.path)) ?? []).filter { $0 != "__MACOSX" && $0 != ".DS_Store" }
        if top.count == 1, !top[0].lowercased().hasSuffix(".app") || job.request.trackSource {
            let inner = out.appendingPathComponent(top[0], isDirectory: true)
            if (try? fm.attributesOfItem(atPath: inner.path))?[.type] as? FileAttributeType == .typeDirectory { return inner }
        }
        return out
    }

    /// Links (relative to the folder) that lead outside the folder they are in, or to a fixed place on this Mac.
    static func escapingLinks(in folder: URL) -> [String] {
        InstallManifest.list(folder).filter { path in
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: folder.appendingPathComponent(path).path) else { return false }
            return ArchiveListing.linkEscapes(target, from: path)
        }
    }

    /// Opens a disk image, hands over what is in it, and always ejects it again, also when the install is cancelled.
    private func withDiskImage(_ image: URL, checked: Assessment, _ job: Job, _ body: (Payload) async throws -> InstallResult) async throws -> InstallResult {
        job.progress(InstallProgress(fraction: 0.85, text: "Opening the disk image…"))
        var agreed = false
        let info = try await runner.run("/usr/bin/hdiutil", ["imageinfo", "-plist", image.path], timeout: 120)
        if info.status == 0, let properties = Self.plist(info.output)?["Properties"] as? [String: Any], (properties["Software License Agreement"] as? Bool) == true {
            if job.request.unattended { throw InstallError.needsPerson("\(job.request.title) asks you to accept its license first. Open ReleaseSync and update it yourself to read it.") }
            let resources = try await runner.run("/usr/bin/hdiutil", ["udifderez", "-xml", image.path], timeout: 120)
            guard let text = Self.license(in: resources.output) else {
                throw InstallError.failed("This disk image has a license to accept, and ReleaseSync can't show it to you. Use Download only, then open the file yourself to read it.")
            }
            job.progress(InstallProgress(fraction: 0.85, text: "Waiting for your answer…"))
            guard await job.ask(.license(text)) != .no else { throw InstallError.cancelled }
            agreed = true
        }
        let root = job.paths.mounts.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        // opening isn't interrupted by a cancel: a half-opened image would stay behind
        var arguments = ["attach", "-nobrowse", "-readonly", "-noautoopen", "-plist", "-mountrandom", root.path, image.path]
        if checked.checksumMatched == true { arguments.insert("-noverify", at: 1) }
        let attach = try await Self.unbroken { [runner, agreed, arguments] in
            agreed ? try await runner.run("/usr/bin/hdiutil", arguments, timeout: 300, input: "Y\n") : try await runner.run("/usr/bin/hdiutil", arguments, timeout: 300)
        }
        let mounts = Self.mountPoints(fromAttachPlist: attach.output)
        guard attach.status == 0, !mounts.isEmpty else {
            await eject(root)
            throw InstallError.failed("macOS couldn't open the disk image" + attach.problem)
        }
        do {
            try Task.checkCancellation()
            // an image can hold several volumes; the one with the app counts
            var found: Payload?, problem: Error?
            for mount in mounts where found == nil { do { found = try payload(in: URL(fileURLWithPath: mount, isDirectory: true), job) } catch { problem = problem ?? error } }
            guard var payload = found else { throw problem! }
            if case .package(let package) = payload {      // macOS Installer may still need the file after the image is gone
                let copy = job.scratch.appendingPathComponent(InstallPlanner.safeName(package.lastPathComponent))
                try fm.copyItem(at: package, to: copy)
                payload = .package(copy)
            }
            let result = try await body(payload)
            await eject(root)
            return result
        } catch { await eject(root); throw error }
    }

    /// Ejects every disk image opened under a folder and removes the folder. A disk that is still being looked at (Spotlight, a virus scanner) gets
    /// a few tries, then it is ejected by force. The folder is only removed when it is empty, so nothing on an image is ever deleted.
    func eject(_ root: URL) async {
        await Task.detached { [runner, fm] in
            for name in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] {
                let mount = root.appendingPathComponent(name).path
                for attempt in 0..<4 {
                    if rmdir(mount) == 0 { break }
                    let r = try? await runner.run("/usr/bin/hdiutil", ["detach", mount] + (attempt == 3 ? ["-force"] : []), timeout: 60)
                    if r?.status == 0 { rmdir(mount); break }
                    try? await Task.sleep(for: .milliseconds(700))
                }
            }
            rmdir(root.path)
        }.value
    }

    static func plist(_ text: String) -> [String: Any]? {
        // the license is printed before the list when there is one
        guard let start = text.range(of: "<?xml", options: .backwards) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: Data(text[start.lowerBound...].utf8), format: nil)) as? [String: Any]
    }

    static func mountPoints(fromAttachPlist text: String) -> [String] {
        ((plist(text)?["system-entities"] as? [[String: Any]]) ?? []).compactMap { $0["mount-point"] as? String }
    }

    /// The license text inside a disk image (in English when it comes in several languages), from `hdiutil udifderez -xml`.
    static func license(in resources: String) -> String? {
        guard let root = plist(resources) else { return nil }
        for type in ["RTF ", "TEXT"] {
            let items = (root[type] as? [[String: Any]]) ?? []
            guard let item = items.first(where: { ($0["Name"] as? String)?.lowercased().contains("english") == true }) ?? items.first, let data = item["Data"] as? Data else { continue }
            let text = type == "TEXT" ? (String(data: data, encoding: .macOSRoman) ?? "") : ((try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil))?.string ?? "")
            let clean = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { return clean }
        }
        return nil
    }

    // MARK: an app

    /// Where the app goes: where it already is, else the folder chosen for it, else Applications, else this person's own Applications folder.
    private func folder(for job: Job) throws -> URL {
        let r = job.request
        if let path = job.record?.bundlePath, job.record?.isSource != true, !path.isEmpty, fm.fileExists(atPath: path) {
            let app = URL(fileURLWithPath: path), folder = app.deletingLastPathComponent()
            if Self.belongsToAdministrator(app) { throw InstallError.failed(Self.administratorProblem(app, "replace")) }
            guard fm.isWritableFile(atPath: folder.path) else { throw InstallError.failed("ReleaseSync can't change anything in \(folder.lastPathComponent), where \(r.title) is, so it wasn't updated.") }
            return folder
        }
        if let chosen = r.folder {
            try? fm.createDirectory(at: chosen, withIntermediateDirectories: true)
            guard fm.isWritableFile(atPath: chosen.path) else { throw InstallError.failed("ReleaseSync can't write to \(chosen.lastPathComponent), the folder chosen for \(r.title). Choose another one in its details.") }
            return chosen
        }
        try? fm.createDirectory(at: job.paths.applications, withIntermediateDirectories: true)
        if fm.isWritableFile(atPath: job.paths.applications.path) { return job.paths.applications }
        do { try fm.createDirectory(at: job.paths.ownApplications, withIntermediateDirectories: true) } catch { throw InstallError.failed("ReleaseSync can't write to the Applications folder. Choose another one in Settings.") }
        return job.paths.ownApplications
    }

    private func installApp(_ source: URL, sha: String, checked: Assessment, _ job: Job) async throws -> InstallResult {
        let r = job.request, name = source.lastPathComponent
        guard InstallPlanner.safeName(name) == name else { throw InstallError.blocked("The app inside \(r.asset.name) has a name ReleaseSync won't use.") }
        let folder = try folder(for: job), final = folder.appendingPathComponent(name, isDirectory: true)
        try needSpace(Self.size(of: source), at: folder)
        let staging = try makeStaging(in: folder)
        defer { finishStaging(staging) }
        let staged = staging.appendingPathComponent(name, isDirectory: true)

        job.progress(InstallProgress(fraction: 0.88, text: "Copying \(name)…"))
        let copy = try await runner.run("/usr/bin/ditto", [source.path, staged.path], timeout: 900)
        guard copy.status == 0 else { throw InstallError.failed("Copying the app failed" + copy.problem) }

        job.progress(InstallProgress(fraction: 0.92, text: "Checking the app…"))
        guard Self.escapingLinks(in: staged).isEmpty else { throw InstallError.blocked(ArchiveListing.linkProblem) }
        guard let plist = Self.infoPlist(staged) else { throw InstallError.failed("\(name) inside \(r.asset.name) isn't a complete Mac app.") }
        if let minimum = plist["LSMinimumSystemVersion"] as? String, InstallPlanner.needsNewerMac(minimum: minimum) {
            let mac = ProcessInfo.processInfo.operatingSystemVersion
            throw InstallError.failed("\(r.title) \(r.tag) needs macOS \(minimum) or later, and this Mac has \(mac.majorVersion).\(mac.minorVersion).")
        }
        try await checkPlace(final, for: r.key, incoming: plist["CFBundleIdentifier"] as? String)      // before anything is asked about, or closed for, an app that isn't this one
        let old = replaced(by: final, job)
        let assessment = job.settings.verify ? try await assess(staged, checked, replacing: old.last) : checked
        try await settle(assessment, job)
        let reopen = try await close(old, title: r.title, unattended: r.unattended, canReopen: true, ask: job.ask, progress: job.progress, undone: "updated")
        // the answers may have taken a while
        try await checkPlace(final, for: r.key, incoming: plist["CFBundleIdentifier"] as? String)
        try Task.checkCancellation()

        // from here on it finishes, whatever happens around it
        job.progress(InstallProgress(fraction: 0.96, text: "Installing…", canCancel: false))
        return try await Self.unbroken { [self] in
            let aside = try swap(staged, to: final, replacing: old, staging: staging, title: r.title)
            if job.settings.markDownloaded { Self.markDownloaded(final) }
            let now = Self.read(final)
            let record = InstallRecord(key: r.key, version: r.tag, bundlePath: final.path, bundleId: now.id, bundleVersion: now.version, installedAt: .now(), assetName: r.asset.name,
                                       sha256: sha, signer: assessment.signer, notarized: job.settings.verify ? assessment.notarized : nil, verifyNote: assessment.summary)
            var result = InstallResult(record: record, assessment: assessment)
            if !keepAside(aside, key: r.key, record: job.record, keep: job.settings.backupsKept) { result.warning = "The version that was replaced couldn't be kept, so it is in the Trash." }
            do { try await store.set(record) } catch { result.warning = "ReleaseSync couldn't save its list of installed apps: \(error.localizedDescription)" }
            if reopen { await MainActor.run { _ = NSWorkspace.shared.open(final) } }
            return result
        }
    }

    /// What an app being put at `final` takes the place of: the installed copy (which may have another name) and whatever is at `final`.
    private func replaced(by final: URL, _ job: Job) -> [URL] {
        var list: [URL] = []
        if let path = job.record?.bundlePath, job.record?.isSource != true, !path.isEmpty, fm.fileExists(atPath: path) { list.append(URL(fileURLWithPath: path, isDirectory: true)) }
        if fm.fileExists(atPath: final.path), !list.contains(where: { Self.same($0, final) }) { list.append(final) }
        return list
    }

    /// A download decides its own name, so it must not be able to take another app's place just by being called the same.
    func checkPlace(_ final: URL, for key: String, incoming id: String?) async throws {
        guard fm.fileExists(atPath: final.path) else { return }
        let name = final.lastPathComponent, all = await store.all()
        if all[key].map({ Self.same(URL(fileURLWithPath: $0.bundlePath), final) }) == true { return }
        if all.values.contains(where: { $0.key != key && Self.same(URL(fileURLWithPath: $0.bundlePath), final) }) { throw InstallError.blocked("\(name) is already there and belongs to another app in your library, so ReleaseSync didn't replace it.") }
        if Self.belongsToAdministrator(final) { throw InstallError.failed(Self.administratorProblem(final, "replace")) }
        guard let there = Self.read(final).id, there == id else { throw InstallError.blocked("There's already a different app called \(name) in \(final.deletingLastPathComponent().lastPathComponent), so ReleaseSync didn't replace it.") }
    }

    /// Adds what macOS says about the app's signature to what is known about the download.
    private func assess(_ app: URL, _ checked: Assessment, replacing old: URL?) async throws -> Assessment {
        var a = checked
        let sign = try await runner.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path], timeout: 300)
        a.signature = Assessment.signature(exitStatus: sign.status, message: sign.combined)
        let gatekeeper = try await runner.run("/usr/sbin/spctl", ["--assess", "--type", "execute", "--verbose=4", app.path], timeout: 300)
        let verdict = Assessment.gatekeeper(exitStatus: gatekeeper.status, output: gatekeeper.combined)
        a.gatekeeperAccepts = verdict.accepts; a.notarized = verdict.notarized; a.signer = verdict.signer
        let display = try await runner.run("/usr/bin/codesign", ["-dv", "--verbose=2", app.path], timeout: 60)
        if a.signature == .signed, a.signer == nil { a.signer = Assessment.signer(fromCodesignDisplay: display.combined) }
        // an update signed by someone else than the app it replaces is how a hijacked project would look
        if let old, let before = Assessment.team(fromCodesignDisplay: try await runner.run("/usr/bin/codesign", ["-dv", "--verbose=2", old.path], timeout: 60).combined) {
            a.differentSigner = before != Assessment.team(fromCodesignDisplay: display.combined)
        }
        return a
    }

    // MARK: helpers

    /// Runs something to its end even when the install around it is cancelled.
    static func unbroken<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T { try await Task.detached(operation: work).value }

    /// Makes sure nothing is running from the given apps, asking the person first. Returns whether they want it opened again afterwards.
    func close(_ apps: [URL], title: String, unattended: Bool, canReopen: Bool, ask: AskPerson, progress: ReportProgress, undone: String) async throws -> Bool {
        func open() async -> [Int32] {
            var ids: [Int32] = []
            for app in apps { ids += await processes.running(in: app, bundleId: Self.read(app).id) }
            return ids
        }
        if apps.contains(where: { Self.same($0, ownApp) }) { throw InstallError.failed("That is ReleaseSync itself, which can't be \(undone) while it is open.") }
        guard !(await open()).isEmpty else { return false }
        if unattended { throw InstallError.skipped("\(title) is running, so it wasn't \(undone). It will be \(undone) after you close it.") }
        progress(InstallProgress(fraction: nil, text: "Waiting for your answer…"))
        let answer = await ask(.quitApp(title, canReopen: canReopen))
        guard answer != .no else { throw InstallError.cancelled }
        progress(InstallProgress(fraction: nil, text: "Closing the app…"))
        let until = Date().addingTimeInterval(quitPatience)
        var helpersAsked = false
        await processes.askToQuit(await open())
        while true {
            let left = await open()
            if left.isEmpty { return answer == .yesAndMore }
            if Date() >= until { throw InstallError.failed("\(title) didn't quit, so it wasn't \(undone). It may be asking you about unsaved work. Quit it yourself and try again.") }
            // helpers that stay behind once the app itself has gone are asked after a moment
            if !helpersAsked, Date().addingTimeInterval(quitPatience / 2) >= until { helpersAsked = true; await processes.askToQuit(left) }
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    func needSpace(_ bytes: Int64, at folder: URL) throws {
        guard bytes > 0, let free = freeSpace(folder), free < bytes else { return }
        throw InstallError.failed("There isn't enough free space: this needs \(Fmt.size(bytes)), and \(free > 0 ? Fmt.size(free) + " is" : "nothing is") free.")
    }

    static func freeSpace(at folder: URL) -> Int64? {
        var place = folder
        while !FileManager.default.fileExists(atPath: place.path), place.path != "/" { place.deleteLastPathComponent() }
        guard let v = try? place.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) else { return nil }
        // the first counts what macOS would clear away, but is 0 on disks that don't have the idea
        return max(v.volumeAvailableCapacityForImportantUsage ?? 0, Int64(v.volumeAvailableCapacity ?? 0))
    }

    static func size(of item: URL) -> Int64 {
        guard let walker = FileManager.default.enumerator(at: item, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let f as URL in walker { total += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        return total
    }

    static func same(_ a: URL, _ b: URL) -> Bool { a.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path }

    static func belongsToAdministrator(_ app: URL) -> Bool { getuid() != 0 && (try? FileManager.default.attributesOfItem(atPath: app.path))?[.ownerAccountID] as? Int == 0 }
    static func administratorProblem(_ app: URL, _ verb: String) -> String {
        "macOS wouldn't let ReleaseSync \(verb) \(app.lastPathComponent), because an administrator or an installer package put it there. Drag it to the Trash in Finder (macOS asks for your password), then try again."
    }

    static func infoPlist(_ app: URL) -> [String: Any]? { NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any] }

    static func read(_ app: URL) -> (id: String?, version: String?) {
        guard let dict = infoPlist(app) else { return (nil, nil) }
        return (dict["CFBundleIdentifier"] as? String, (dict["CFBundleShortVersionString"] as? String) ?? (dict["CFBundleVersion"] as? String))
    }

    /// Flags something as downloaded from the internet, as a browser does, so macOS asks once before the first launch.
    static func markDownloaded(_ item: URL) {
        var values = URLResourceValues()
        values.quarantineProperties = [kLSQuarantineAgentNameKey as String: "ReleaseSync", kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
                                       kLSQuarantineTimeStampKey as String: Date()]
        var url = item
        try? url.setResourceValues(values)
    }

    // MARK: folders that only exist while something is put in place

    static let stagingName = #"^\.ReleaseSync-[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}$"#

    /// A hidden folder next to where something goes, so putting it in place is only a rename.
    func makeStaging(in folder: URL) throws -> URL {
        let staging = folder.appendingPathComponent(".ReleaseSync-" + UUID().uuidString, isDirectory: true)
        do { try fm.createDirectory(at: staging, withIntermediateDirectories: true) } catch { throw InstallError.failed("ReleaseSync can't write to \(folder.lastPathComponent): \(error.localizedDescription)") }
        activeLock.lock(); active.insert(staging.lastPathComponent); activeLock.unlock()
        return staging
    }

    /// Removes a staging folder, unless it still holds an app that was replaced and couldn't be kept anywhere else.
    func finishStaging(_ staging: URL) {
        rmdir(staging.appendingPathComponent("replaced").path)
        if !fm.fileExists(atPath: staging.appendingPathComponent("replaced").path) { try? fm.removeItem(at: staging) }
        activeLock.lock(); active.remove(staging.lastPathComponent); activeLock.unlock()
    }

    func isActive(_ staging: String) -> Bool { activeLock.lock(); defer { activeLock.unlock() }; return active.contains(staging) }
}
