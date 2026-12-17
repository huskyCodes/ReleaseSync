import ReleaseSyncKit
import XCTest
@testable import ReleaseSync

/// Hands over files from disk instead of the internet.
struct LocalDownloader: Downloading {
    var checksumTexts: [String: String] = [:]
    var virusTotalAnswer = VirusTotalResult()
    /// Waits here before handing over a file, so a test can do something while it "downloads".
    var pause: Duration = .zero
    func download(_ url: URL, to destination: URL, expectedSize: Int64, progress: @escaping @Sendable (DownloadProgress) -> Void) async throws {
        progress(DownloadProgress(done: 1, total: 10))
        if pause > .zero { try await Task.sleep(for: pause) }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: url.path), to: destination)
        progress(DownloadProgress(done: 10, total: 10))
    }
    func text(_ url: URL, maxBytes: Int) async throws -> String {
        guard let t = checksumTexts[url.lastPathComponent] else { throw DownloadError(message: "none") }
        return t
    }
    func virusTotal(sha256: String, key: String) async -> VirusTotalResult { virusTotalAnswer }
}

final class Calls: @unchecked Sendable {
    private let lock = NSLock(); private var list: [[String]] = []
    func add(_ x: [String]) { lock.lock(); list.append(x); lock.unlock() }
    var all: [[String]] { lock.lock(); defer { lock.unlock() }; return list }
}

/// Programs that "run" until they are asked to quit, or that refuse to.
final class FakeProcesses: AppProcesses, @unchecked Sendable {
    private let lock = NSLock(); private var ids: [Int32]; private let refuses: Bool; private var asks = 0
    init(_ ids: [Int32] = [], refuses: Bool = false) { self.ids = ids; self.refuses = refuses }
    var asked: Int { lock.withLock { asks } }
    func running(in app: URL, bundleId: String?) async -> [Int32] { lock.withLock { ids } }
    func askToQuit(_ which: [Int32]) async { lock.withLock { asks += 1; if !refuses { ids = [] } } }
}

/// Runs the real tools, except the ones a test answers itself.
struct FakeRunner: ProcessRunning {
    var answer: @Sendable (String, [String]) async throws -> ProcessResult?
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) async throws -> ProcessResult {
        if let r = try await answer((executable as NSString).lastPathComponent, arguments) { return r }
        return try await ProcessRunner().run(executable, arguments, timeout: timeout)
    }
}

/// Real apps, zips and disk images in a temporary folder. Nothing outside it is touched.
class InstallerTestCase: XCTestCase {
    var root: URL!
    var fm: FileManager { .default }
    let key = "github:fake/pixel"

    override func setUp() {
        root = fm.temporaryDirectory.appendingPathComponent("RSInstall-" + UUID().uuidString, isDirectory: true).resolvingSymlinksInPath()
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDown() { try? fm.removeItem(at: root) }

    func at(_ name: String) -> URL { root.appendingPathComponent(name, isDirectory: true) }
    var applications: URL { at("Applications") }
    var backups: URL { at("Backups") }
    var store: InstallStore { InstallStore(url: root.appendingPathComponent("installs.json")) }

    func installer(_ settings: InstallerSettings = InstallerSettings(markDownloaded: false), downloader: Downloading = LocalDownloader(), runner: ProcessRunning = ProcessRunner(), processes: AppProcesses = FakeProcesses()) -> MacInstaller {
        try? fm.createDirectory(at: applications, withIntermediateDirectories: true)
        let m = MacInstaller(paths: InstallPaths(applications: applications, backups: backups, downloads: at("Downloads")), store: store, runner: runner, downloader: downloader)
        m.settings = { settings }
        m.processes = processes
        m.quitPatience = 1
        let trashed = at("Trash")
        m.trash = { item in
            try FileManager.default.createDirectory(at: trashed, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: item, to: trashed.appendingPathComponent(UUID().uuidString.prefix(6) + " " + item.lastPathComponent))
        }
        return m
    }
    var trashed: [String] { ((try? fm.contentsOfDirectory(atPath: at("Trash").path)) ?? []).map { String($0.dropFirst(7)) }.sorted() }

    /// A tiny app: an Info.plist and an executable. Not signed.
    @discardableResult
    func makeApp(named name: String = "Pixel", in folder: String = "src-" + UUID().uuidString, id: String = "test.releasesync.fake", version: String = "1.0", extra: [String: Any] = [:]) throws -> URL {
        let app = at(folder).appendingPathComponent(name + ".app", isDirectory: true)
        let macos = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try fm.createDirectory(at: macos, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version, "CFBundleExecutable": "fake", "CFBundleName": name, "CFBundlePackageType": "APPL"].merging(extra) { $1 }
        try (plist as NSDictionary).write(to: app.appendingPathComponent("Contents/Info.plist"))
        let exe = macos.appendingPathComponent("fake")
        try "#!/bin/sh\nexit 0\n".write(to: exe, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        return app
    }

    @discardableResult
    func tool(_ path: String, _ arguments: [String], in folder: URL? = nil) async throws -> ProcessResult {
        let r = try await ProcessRunner().run(path, arguments, timeout: 120)
        XCTAssertEqual(r.status, 0, r.combined)
        return r
    }
    func served(_ name: String) throws -> URL { try fm.createDirectory(at: at("served"), withIntermediateDirectories: true); return at("served").appendingPathComponent(name) }

    func zip(_ item: URL, as name: String = "Pixel-mac.zip") async throws -> URL {
        let z = try served(name); try? fm.removeItem(at: z)
        try await tool("/usr/bin/ditto", ["-c", "-k", "--keepParent", item.path, z.path])
        return z
    }
    func diskImage(_ folder: URL, as name: String = "Pixel.dmg", volume: String = "RSTestVolume") async throws -> URL {
        let dmg = try served(name)
        let made = try await ProcessRunner().run("/usr/bin/hdiutil", ["create", "-quiet", "-srcfolder", folder.path, "-format", "UDZO", "-volname", volume, dmg.path], timeout: 120)
        try XCTSkipIf(made.status != 0, "can't make a disk image here: \(made.error)")
        return dmg
    }

    func request(_ file: URL, version: String = "v1.0", digest: String? = nil, trust: Bool = true, unattended: Bool = false, folder: URL? = nil, source: Bool = false) -> MacInstaller.Request {
        MacInstaller.Request(key: key, owner: "fake", repo: "pixel", tag: version, asset: AssetInfo(name: file.lastPathComponent, url: file.absoluteString, size: 10, digest: digest), siblings: [],
                             trustUnsigned: trust, trackSource: source, unattended: unattended, folder: folder)
    }
    @discardableResult
    func install(_ m: MacInstaller, _ r: MacInstaller.Request, answer: InstallAnswer = .yes) async throws -> InstallResult { try await m.install(r, progress: { _ in }, ask: { _ in answer }) }

    /// Runs something that should stop with an `InstallError`, and gives back its words.
    func stopped(_ work: () async throws -> Void, _ line: UInt = #line) async -> InstallError {
        do { try await work() } catch let e as InstallError { return e } catch { XCTFail("\(error)", line: line) }
        XCTFail("it should have stopped", line: line); return .cancelled
    }
    func version(_ app: String = "Pixel.app") -> String? { MacInstaller.read(applications.appendingPathComponent(app)).version }
    func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }
    /// Nothing hidden is left next to the apps, and nothing unpacked or opened anywhere.
    func assertTidy(_ line: UInt = #line) {
        XCTAssertFalse(((try? fm.contentsOfDirectory(atPath: applications.path)) ?? []).contains { $0.hasPrefix(".ReleaseSync") }, "staging left behind", line: line)
        for name in ["Working", "Disk images"] { XCTAssertEqual((try? fm.contentsOfDirectory(atPath: at(name).path)) ?? [], [], name, line: line) }
    }
}
