import XCTest
@testable import ReleaseSyncKit

final class ImporterTests: XCTestCase {
    func names(_ r: Importer.Result) -> [String] { r.entries.map { "\($0.owner)/\($0.repo)" } }

    func testLinksAndPlainLinesAreFoundOnceEach() {
        let text = """
        Some notes
        https://github.com/rxhanson/Rectangle
        git@github.com:iina/iina.git
        rxhanson/rectangle
        fake/tool
        https://example.test/not/github
        """
        XCTAssertEqual(names(Importer.parse(text)), ["rxhanson/Rectangle", "iina/iina", "fake/tool"])
    }

    func testAReleaseSyncExportIsReadWithItsGroupsAndPrereleases() {
        let json = #"{"format":"releasesync","version":1,"apps":[{"url":"https://github.com/a/b","name":"Bee","group":"Tools","includePrereleases":true},{"url":"https://gitlab.com/x/y"},{"name":"no url"},{"url":"https://github.com/a/b.git"}]}"#
        let r = Importer.parse(json)
        XCTAssertEqual(names(r), ["a/b", "x/y"])
        XCTAssertEqual(r.entries[0].name, "Bee"); XCTAssertEqual(r.entries[0].group, "Tools"); XCTAssertTrue(r.entries[0].prereleases)
        XCTAssertEqual(r.entries[1].source, "gitlab"); XCTAssertEqual(r.skipped, 1, "the one with no link")
    }

    func testAnObtainiumExportIsRead() {
        let json = #"[{"url":"https://github.com/c/d","categories":["Media"],"additionalSettings":"{\"includePrereleases\":true}"}]"#
        let r = Importer.parse(json)
        XCTAssertEqual(r.entries.first?.group, "Media"); XCTAssertEqual(r.entries.first?.prereleases, true)
    }

    func testBrokenJsonFallsBackToTextScanning() {
        XCTAssertEqual(names(Importer.parse("[ not json https://github.com/e/f")), ["e/f"])
        XCTAssertTrue(Importer.parse("nothing useful here").entries.isEmpty)
    }

    func testWhatWeExportTheImporterReadsBack() {
        var a = SyncApp(); a.owner = "fake"; a.repo = "one"; a.key = "github:fake/one"; a.group = "Tools"; a.includePrereleases = true; a.displayName = "One!"
        var b = SyncApp(); b.owner = "fake"; b.repo = "two"; b.key = "github:fake/two"
        let back = Importer.parse(Importer.exportJSON([a, b], exported: Timestamp(text: "2026-01-01T12:00:00Z")!))
        XCTAssertEqual(names(back), ["fake/one", "fake/two"])
        XCTAssertEqual(back.entries[0].name, "One!"); XCTAssertEqual(back.entries[0].group, "Tools"); XCTAssertTrue(back.entries[0].prereleases)
        XCTAssertEqual(names(Importer.parse(Importer.exportLinks([a, b]))), ["fake/one", "fake/two"])
    }

    func testGitLabAndCodebergLinksCountAndOtherPagesDoNot() {
        let r = Importer.parse("see https://gitlab.com/group/sub/thing/-/releases, https://codeberg.org/fake/one.\nhttps://gist.github.com/someone/abc123\nhttps://github.com/sponsors/someone\nhttps://example.test/a/b")
        XCTAssertEqual(r.entries.map(\.key), ["gitlab:group/sub/thing", "codeberg:fake/one"])
    }

    func testASelfHostedProjectSurvivesABackup() {
        var a = SyncApp(); a.source = "forgejo:git.example.test"; a.owner = "fake"; a.repo = "server"; a.key = "forgejo:git.example.test:fake/server"
        XCTAssertEqual(Importer.parse(Importer.exportJSON([a])).entries.map(\.key), [a.key])
        let lying = #"[{"url":"https://git.example.test/a/b","source":"forgejo:other.example.test"},{"url":"https://git.example.test/a/b"}]"#
        XCTAssertEqual(Importer.parse(lying).skipped, 2, "the kind of site must be known and be about that site")
    }

    func testAFileMadeOnWindowsOpens() {
        XCTAssertEqual(names(Importer.parse("\u{FEFF}{\"apps\":[{\"url\":\"https://github.com/a/b\",\"group\":\"Tools\"},]}")), ["a/b"], "an invisible mark at the start, and a comma too many")
        XCTAssertEqual(names(Importer.parse("\u{FEFF}https://github.com/a/b\r\nc/d\r\n")), ["a/b", "c/d"])
    }
}
