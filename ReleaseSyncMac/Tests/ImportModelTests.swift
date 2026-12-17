import ReleaseSyncKit
import XCTest
@testable import ReleaseSync

@MainActor
final class ImportModelTests: XCTestCase {
    private var r: ScanRig!
    override func setUp() async throws { try await MainActor.run { r = try ScanRig() } }
    override func tearDown() async throws { await MainActor.run { r.clean(); r = nil } }

    func testWhatWasFoundIsShownBeforeAnythingIsImported() async {
        await r.has("fake", "here")
        r.importer.text = "https://github.com/fake/here\nfake/new\nhttps://gitlab.com/group/sub/thing"
        await r.importer.look()
        XCTAssertEqual(r.importer.found?.fresh.map(\.key), ["github:fake/new", "gitlab:group/sub/thing"]); XCTAssertEqual(r.importer.found?.already, 1)
        XCTAssertEqual(r.library.apps.count, 1)
    }

    func testProjectsKeepTheSiteTheyAreOn() async {
        // sites that are having trouble: that is no reason to leave the projects out
        for path in ["/api/v4/projects/group/sub/thing", "/api/v4/projects/group/sub/thing/releases", "/api/v1/repos/fake/one", "/api/v1/repos/fake/one/releases", "/repos/fake/two", "/repos/fake/two/releases"] { ScanRig.answers[path] = reply(503) }
        r.importer.text = "https://gitlab.com/group/sub/thing\nhttps://codeberg.org/fake/one\nfake/two"; r.importer.group = "Imported"
        await r.importer.run()
        XCTAssertEqual(Set(r.library.apps.map(\.key)), ["gitlab:group/sub/thing", "codeberg:fake/one", "github:fake/two"], "AddModel.importList has to use each entry's own source")
        XCTAssertEqual(Set(r.library.apps.compactMap(\.group)), ["Imported"]); XCTAssertEqual(r.importer.text, ""); XCTAssertTrue(r.importer.status.hasPrefix("Imported 3 projects"), r.importer.status)
    }

    func testACopyThatIsHereIsTrackedInsteadOfInstalledAgain() async throws {
        r.project("fake", "here", tags: ["v2.0", "v1.0"]); r.project("fake", "away", tags: ["v1.0"])
        try r.app("Here", id: "org.example.here")
        r.importer.text = "fake/here\nfake/away"; r.importer.matchInstalled = false; r.importer.installAfter = true
        await r.importer.run()
        XCTAssertEqual(r.install.installedVersion(for: "github:fake/here"), "v1.0"); XCTAssertNil(r.install.records["github:fake/away"], "it has no download for the Mac")
        XCTAssertTrue(r.importer.status.contains("1 already on this Mac"), r.importer.status); XCTAssertTrue(r.importer.status.contains("1 not installed"), r.importer.status)
        XCTAssertFalse(r.importer.isWorking)
    }

    func testFilesAreOpenedAndAWrongOneIsSaidSo() async throws {
        let file = r.root.appendingPathComponent("backup.json")
        var a = SyncApp(); a.owner = "fake"; a.repo = "one"; a.key = "github:fake/one"; a.group = "Tools"
        try Data(Importer.exportJSON([a]).utf8).write(to: file)
        await r.importer.load(file)
        XCTAssertEqual(r.importer.found?.fresh.first?.group, "Tools")
        await r.importer.load(r.root)
        XCTAssertEqual(r.toasts.items.last?.message, "That file couldn't be read.")
    }
}

@MainActor
final class ActivityLogTests: XCTestCase {
    func testEntriesAreGroupedByDayNewestFirst() {
        let log = ActivityLog(), now = Date()
        log.add("old", at: now.addingTimeInterval(-3 * 86_400)); log.add("first", at: now.addingTimeInterval(-1)); log.add("second", .error, at: now)
        XCTAssertEqual(log.days.first?.entries.first?.text, "second"); XCTAssertEqual(log.days.last?.entries.map(\.text), ["old"])
        XCTAssertEqual(ActivityPage.title(now), "TODAY")
        log.clear(); XCTAssertTrue(log.days.isEmpty)
    }
}
