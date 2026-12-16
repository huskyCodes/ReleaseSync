import ReleaseSyncKit
import XCTest
@testable import ReleaseSync

/// A made-up folder of apps, a library in a temporary file and a made-up GitHub, for everything that looks at "what is on this Mac".
@MainActor
final class ScanRig {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("RSScan-" + UUID().uuidString, isDirectory: true)
    let asked = Asked(), log = ActivityLog(), toasts = Toasts(), defaults = UserDefaults(suiteName: "RSScan-" + UUID().uuidString)!
    let library: LibraryModel, install: InstallModel, prefs: ViewPrefs, scan: ScanModel, add: AddModel, importer: ImportModel
    /// Answers by path; anything else is "not found".
    nonisolated(unsafe) static var answers: [String: HTTPReply] = [:]

    init(token: String? = nil, casks: [URL] = []) throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Apps"), withIntermediateDirectories: true)
        let secrets = MemorySecrets(), asked = self.asked
        if let token { try secrets.write(SecretTarget.gitHubToken, token) }
        library = LibraryModel(secrets: secrets, store: LibraryStore(url: root.appendingPathComponent("library.json")),
                               client: SourceClient(send: { r in asked.add(r.url!.host! + r.url!.path); return Self.answers[r.url!.path] ?? reply(404) }, sleep: { _ in }))
        library.load()
        install = InstallModel(installer: MacInstaller(paths: InstallPaths(applications: root, backups: root, downloads: root), store: InstallStore(url: root.appendingPathComponent("installs.json"))), log: log, toasts: toasts)
        prefs = ViewPrefs(defaults: defaults)
        scan = ScanModel(folders: [root.appendingPathComponent("Apps")], casks: casks)
        scan.connect(library: library, install: install, prefs: prefs, toasts: toasts, log: log)
        add = AddModel(library: library, install: install, toasts: toasts, log: log)
        importer = ImportModel(library: library, install: install, add: add, scan: scan, toasts: toasts, log: log)
    }

    var apps: URL { root.appendingPathComponent("Apps", isDirectory: true) }
    func clean() { try? FileManager.default.removeItem(at: root); Self.answers = [:] }

    @discardableResult
    func app(_ name: String, in folder: String = "", id: String, version: String = "1.0", extra: [String: Any] = [:]) throws -> URL {
        let url = apps.appendingPathComponent(folder).appendingPathComponent(name + ".app", isDirectory: true), contents = url.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist = ["CFBundleIdentifier": id, "CFBundleName": name, "CFBundleShortVersionString": version].merging(extra) { $1 }
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: url.appendingPathComponent("Contents/Info.plist"))
        return url
    }

    func project(_ owner: String, _ repo: String, tags: [String], stars: Int = 50) {
        Self.answers["/repos/\(owner)/\(repo)"] = reply(200, #"{"full_name":"\#(owner)/\#(repo)","name":"\#(repo)","owner":{"login":"\#(owner)"},"stargazers_count":\#(stars)}"#)
        let list = tags.enumerated().map { #"{"tag_name":"\#($1)","published_at":"20\#(26 - $0)-01-01T00:00:00Z","assets":[]}"# }.joined(separator: ",")
        Self.answers["/repos/\(owner)/\(repo)/releases"] = reply(200, "[\(list)]")
    }
    func searchFinds(_ repos: [(String, String, Int)]) {
        let items = repos.map { #"{"full_name":"\#($0.0)/\#($0.1)","name":"\#($0.1)","owner":{"login":"\#($0.0)"},"stargazers_count":\#($0.2)}"# }.joined(separator: ",")
        Self.answers["/search/repositories"] = reply(200, #"{"items":[\#(items)]}"#)
    }
    func row(_ name: String) -> ScanModel.Row? { scan.rows.first { $0.app.name == name } }
    func has(_ owner: String, _ repo: String) async { await library.edit { LibraryEdits.addApp(source: "github", owner: owner, repo: repo, in: &$0, now: $1) } }
}

@MainActor
final class ScanModelTests: XCTestCase {
    private var rigs: [ScanRig] = []
    private func rig(token: String? = nil, casks: [URL] = []) throws -> ScanRig { let r = try ScanRig(token: token, casks: casks); rigs.append(r); return r }
    override func tearDown() async throws { await MainActor.run { rigs.forEach { $0.clean() }; rigs = [] } }

    func testAppsAreFoundOneFolderDeepWithoutApplesOwnAndWithoutFollowingLinks() async throws {
        let r = try rig()
        try r.app("Plain", id: "org.example.plain"); try r.app("Fruit", id: "com.apple.Fruit"); try r.app("Tiny Tool", in: "Utilities", id: "org.example.tiny"); try r.app("TooDeep", in: "Utilities/More/Deeper", id: "org.example.deep")
        let outside = r.root.appendingPathComponent("Elsewhere.app/Contents"); try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleName": "Elsewhere"], format: .xml, options: 0).write(to: outside.appendingPathComponent("Info.plist"))
        try FileManager.default.createSymbolicLink(at: r.apps.appendingPathComponent("Elsewhere.app"), withDestinationURL: outside.deletingLastPathComponent())
        await r.scan.scan()
        XCTAssertEqual(Set(r.scan.rows.map(\.app.name)), ["Plain", "Tiny Tool"])
        XCTAssertNotNil(r.scan.lastScan); XCTAssertTrue(r.asked.paths.isEmpty, "reading the apps asks no website")
    }

    func testEveryWayAnAppCanNameItsProject() async throws {
        let casks = FileManager.default.temporaryDirectory.appendingPathComponent("RSCask-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: casks) }
        let payload = #"[{"url":"https://github.com/fake/brewed/releases/download/v1/B.dmg","artifacts":[{"app":["Brewed.app"]},{"uninstall":[{"quit":"org.example.brewed"}]}]},{"url":"https://github.com/fake/namesake/releases/download/v1/N.dmg","artifacts":[{"app":["Namesake.app"]}]}]"#
        try JSONSerialization.data(withJSONObject: ["payload": payload]).write(to: casks)
        let r = try rig(casks: [casks])
        for p in ["feed", "electric", "brewed"] { r.project("fake", p, tags: ["v1.0"]) }
        r.project("rxhanson", "Rectangle", tags: ["v1.0"])
        await r.has("fake", "mine")
        try r.app("Feed", id: "org.example.feed", extra: ["SUFeedURL": "https://raw.githubusercontent.com/fake/feed/main/appcast.xml"])
        let electric = try r.app("Electric", id: "org.example.electric")
        try Data("provider: github\nowner: fake\nrepo: electric\n".utf8).write(to: electric.appendingPathComponent("Contents/Resources/app-update.yml"))
        try r.app("Renamed", id: "com.knollsoft.Rectangle"); try r.app("Brewed", id: "org.example.brewed"); try r.app("Namesake", id: "org.example.namesake"); try r.app("Mine", id: "org.example.mine"); try r.app("Unknown", id: "org.example.unknown")
        await r.scan.scan()
        XCTAssertEqual(r.row("Feed")?.kind, .app); XCTAssertEqual(r.row("Feed")?.ref?.key, "github:fake/feed")
        XCTAssertEqual(r.row("Electric")?.ref?.key, "github:fake/electric"); XCTAssertEqual(r.row("Renamed")?.kind, .known); XCTAssertEqual(r.row("Brewed")?.kind, .homebrew)
        XCTAssertEqual(r.row("Namesake")?.kind, .possible, "only the name agrees, so it is a guess"); XCTAssertFalse(r.scan.canSelect(try XCTUnwrap(r.row("Namesake"))))
        XCTAssertEqual(r.row("Mine")?.kind, .library); XCTAssertNil(r.row("Unknown")?.ref)
        let s = r.scan.sections
        XCTAssertEqual(s.counts, [.all: 7, .linked: 5, .guesses: 1, .inLibrary: 0, .other: 1])
        r.scan.filter = .other; XCTAssertEqual(r.scan.sections.other.map(\.app.name), ["Unknown"]); XCTAssertTrue(r.scan.sections.linked.isEmpty)
        r.scan.filter = .all; r.scan.query = "rxhanson"; XCTAssertEqual(r.scan.sections.linked.map(\.app.name), ["Renamed"])
    }

    func testAddingTracksTheCopyThatIsHereAndInstallsNothing() async throws {
        let r = try rig()
        r.project("fake", "old", tags: ["v2.0", "v1.0"]); r.project("fake", "current", tags: ["v1.0"])
        await r.has("fake", "already")
        try r.app("Old", id: "org.example.old", extra: ["SUFeedURL": "https://github.com/fake/old/releases.atom"])
        try r.app("Current", id: "org.example.current", extra: ["SUFeedURL": "https://github.com/fake/current/releases.atom"])
        let already = try r.app("Already", id: "org.example.already", version: "3.1")
        await r.scan.scan()
        XCTAssertEqual(r.scan.selectedCount, 3); XCTAssertEqual(r.scan.statusText(r.row("Old")!).text, "Update available: 1.0 → v2.0"); XCTAssertEqual(r.scan.statusText(r.row("Current")!).text, "Up to date (v1.0)")
        let updates = await r.scan.addSelected()
        XCTAssertEqual(updates, 1)
        XCTAssertEqual(Set(r.library.apps.map(\.key)), ["github:fake/old", "github:fake/current", "github:fake/already"])
        XCTAssertEqual(r.install.installedVersion(for: "github:fake/old"), "v1.0", "1.0 is the release v1.0"); XCTAssertEqual(r.install.installedVersion(for: "github:fake/already"), "3.1", "tracked even though its releases couldn't be read")
        XCTAssertEqual(r.install.records["github:fake/already"].map { URL(fileURLWithPath: $0.bundlePath).resolvingSymlinksInPath() }, already.resolvingSymlinksInPath())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: r.apps.path).count, 3, "no second copy")
        XCTAssertTrue(r.scan.rows.allSatisfy(r.scan.isTracked)); XCTAssertEqual(r.scan.selectedCount, 0); XCTAssertEqual(r.toasts.items.last?.message, "Added 3 apps. 1 has an update waiting"); XCTAssertEqual(r.toasts.items.count, 1)
        XCTAssertFalse(r.asked.paths.contains { !$0.hasPrefix("api.github.com/repos/") })
    }

    func testAddingWorksWhenGitHubsAllowanceIsUsedUp() async throws {
        let r = try rig()
        let none = reply(403, "{}", headers: ["x-ratelimit-remaining": "0", "x-ratelimit-limit": "60"])
        for p in ["one", "two"] { ScanRig.answers["/repos/fake/\(p)"] = none; ScanRig.answers["/repos/fake/\(p)/releases"] = none; try r.app(p, id: "org.example." + p, version: "1.5", extra: ["SUFeedURL": "https://github.com/fake/\(p)/a.xml"]) }
        await r.scan.scan()
        XCTAssertTrue(r.scan.status.contains("rate limit"), r.scan.status); XCTAssertEqual(r.scan.rows.filter { $0.ref != nil }.count, 2)
        await r.scan.addSelected()
        XCTAssertEqual(r.install.records.count, 2); XCTAssertEqual(r.install.installedVersion(for: "github:fake/one"), "1.5")
        XCTAssertEqual(r.toasts.items.last?.kind, .warn)
    }

    func testALongListIsNotLookedUpWithoutATokenAndNeverNeedsOne() async throws {
        let r = try rig()
        for i in 0..<12 { r.project("fake", "tool\(i)", tags: ["v1.0"]); try r.app("Tool\(i)", id: "org.example.tool\(i)", extra: ["SUFeedURL": "https://github.com/fake/tool\(i)/a.xml"]) }
        await r.scan.scan()
        XCTAssertTrue(r.asked.paths.isEmpty); XCTAssertEqual(r.scan.selectedCount, 12)
        let t = try rig(token: "fake-token"); for i in 0..<12 { try t.app("Tool\(i)", id: "org.example.tool\(i)", extra: ["SUFeedURL": "https://github.com/fake/tool\(i)/a.xml"]) }
        await t.scan.scan()
        XCTAssertEqual(t.scan.rows.filter { $0.releases != nil }.count, 12)
    }

    func testAGuessIsNeverAcceptedWithoutThePersonAndTheAnswerIsRemembered() async throws {
        let r = try rig()
        try r.app("Apollo", id: "com.smallco.Apollo")
        r.searchFinds([("bigteam", "apollo", 9000), ("smallco", "apollo", 90)]); r.project("bigteam", "apollo", tags: ["v1.0"]); r.project("smallco", "apollo", tags: ["v1.0"])
        await r.scan.scan()
        let id = try XCTUnwrap(r.row("Apollo")?.id)
        await r.scan.lookUp(id)
        XCTAssertEqual(r.row("Apollo")?.kind, .likely); XCTAssertEqual(r.row("Apollo")?.ref?.key, "github:smallco/apollo")
        r.scan.selectAll(true); XCTAssertEqual(r.scan.selectedCount, 0)
        r.scan.dismiss(id)
        XCTAssertEqual(r.row("Apollo")?.ref?.key, "github:bigteam/apollo", "the next best one"); XCTAssertEqual(r.row("Apollo")?.kind, .possible)
        await r.scan.confirm(id)
        XCTAssertEqual(r.row("Apollo")?.kind, .person); XCTAssertEqual(r.scan.selectedCount, 1); XCTAssertEqual(r.row("Apollo")?.latest, "v1.0")

        // another run of the app knows both answers
        let later = ScanModel(folders: [r.apps], casks: [])
        later.connect(library: r.library, install: r.install, prefs: ViewPrefs(defaults: r.defaults), toasts: r.toasts, log: r.log)
        await later.scan()
        XCTAssertEqual(later.rows.first?.ref?.key, "github:bigteam/apollo"); XCTAssertEqual(later.rows.first?.kind, .person)
        later.dismiss(id); XCTAssertNil(later.rows.first?.ref)
        await later.lookUp(id); XCTAssertNil(later.rows.first?.ref, "both were said no to"); XCTAssertEqual(later.rows.first?.note, "No match found on GitHub")
    }

    func testLookingUpEverythingStopsAtGitHubsLimit() async throws {
        let r = try rig()
        for n in ["First", "Second", "Third"] { try r.app(n, id: "org.example." + n) }
        try r.app("Big Thing", id: "com.microsoft.big")
        ScanRig.answers["/search/repositories"] = reply(403, "{}")
        await r.scan.scan()
        XCTAssertTrue(r.scan.canLookUpAll)
        await r.scan.lookUpAll()
        XCTAssertEqual(r.asked.paths.count, 1, "it doesn't go on asking"); XCTAssertTrue(r.scan.status.contains("limit"), r.scan.status)
        r.searchFinds([])
        await r.scan.lookUpAll()
        XCTAssertEqual(r.asked.paths.count, 4, "not the app of a big company, which is hidden"); XCTAssertFalse(r.scan.canLookUpAll); XCTAssertFalse(r.scan.isWorking)
    }

    func testLinkingByHand() async throws {
        let r = try rig()
        try r.app("Handmade", id: "org.example.handmade"); r.project("fake", "handmade", tags: ["v1.0"])
        ScanRig.answers["/api/v1/repos/fake/hosted"] = reply(200, #"{"full_name":"fake/hosted","name":"hosted","owner":{"login":"fake"}}"#); ScanRig.answers["/api/v1/repos/fake/hosted/releases"] = reply(200, "[]")
        await r.scan.scan()
        let id = try XCTUnwrap(r.row("Handmade")?.id)
        let nonsense = await r.scan.link(id, to: "not an address"); XCTAssertEqual(nonsense, "That doesn't look like a repository address.")
        let missing = await r.scan.link(id, to: "fake/missing"); XCTAssertNotNil(missing); XCTAssertNil(r.row("Handmade")?.ref, "it stays as it was")
        let ok = await r.scan.link(id, to: "https://github.com/fake/handmade"); XCTAssertNil(ok); XCTAssertEqual(r.row("Handmade")?.kind, .person)
        let hosted = await r.scan.link(id, to: "https://git.example.test/fake/hosted"); XCTAssertNil(hosted); XCTAssertEqual(r.row("Handmade")?.ref?.source, "forgejo:git.example.test")
        await r.scan.addSelected()
        XCTAssertEqual(r.library.apps.map(\.key), ["forgejo:git.example.test:fake/hosted"])
    }

    func testExtraFoldersAreLookedInAndRemembered() async throws {
        let r = try rig()
        let other = r.root.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: try r.app("Portable", id: "org.example.portable"), to: other.appendingPathComponent("Portable.app"))
        XCTAssertTrue(r.scan.addFolder(other)); XCTAssertFalse(r.scan.addFolder(other)); XCTAssertFalse(r.scan.addFolder(r.apps), "a usual folder")
        await r.scan.scan()
        XCTAssertEqual(r.scan.rows.map(\.app.name), ["Portable"]); XCTAssertEqual(ViewPrefs(defaults: r.defaults).scanFolders.count, 1)
        r.scan.removeFolder(r.prefs.scanFolders[0]); await r.scan.scan(); XCTAssertTrue(r.scan.rows.isEmpty)
    }

    func testTheDemoChangesNothing() async {
        let m = AppModels.demo(), before = m.scan.rows
        m.scan.dismiss(before[0].id); await m.scan.scan(); await m.scan.lookUpAll(); let n = await m.scan.addSelected()
        XCTAssertEqual(m.scan.rows, before); XCTAssertEqual(n, 0)
    }
}
