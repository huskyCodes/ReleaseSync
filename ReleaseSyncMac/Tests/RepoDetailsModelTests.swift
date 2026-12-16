import ReleaseSyncKit
import XCTest
@testable import ReleaseSync

@MainActor
final class RepoDetailsModelTests: XCTestCase {
    func make(asked: Asked, status: Int = 200) -> (RepoDetailsModel, LibraryModel, AddModel) {
        let client = SourceClient(send: { r in
            asked.add(r.url!.path)
            guard status == 200 else { return reply(status) }
            switch r.url!.path {
            case "/repos/fake/cool": return reply(200, #"{"full_name":"fake/cool","name":"cool","owner":{"login":"fake"},"stargazers_count":500,"created_at":"2020-01-01T00:00:00Z","license":{"spdx_id":"MIT"}}"#)
            case "/repos/fake/cool/releases": return reply(200, #"[{"tag_name":"v2-beta","prerelease":true,"published_at":"2026-02-01T00:00:00Z"},{"tag_name":"v1","published_at":"2026-01-01T00:00:00Z","assets":[{"name":"Cool.dmg","browser_download_url":"https://e.test/Cool.dmg"}]}]"#)
            case "/repos/fake/cool/readme": return reply(200, "# Cool\n\nA **nice** tool.")
            case "/users/fake": return reply(200, #"{"login":"fake","type":"Organization"}"#)
            default: return reply(404)
            }
        }, sleep: { _ in })
        let library = LibraryModel(secrets: MemorySecrets(), store: temporaryStore(), client: client)
        library.load()
        let log = ActivityLog(), toasts = Toasts()
        return (RepoDetailsModel(library: library, toasts: toasts), library, AddModel(library: library, install: InstallModel(showing: [:], log: log, toasts: toasts), toasts: toasts, log: log))
    }

    func testEverythingAboutAProjectAndAddingItAsksForNothingTwice() async throws {
        let asked = Asked(), (m, _, add) = make(asked: asked)
        var item = TryLaterItem(); item.source = "github"; item.owner = "fake"; item.repo = "cool"
        await m.open(item)
        guard case .shown(let d) = m.stage else { return XCTFail("\(m.stage)") }
        XCTAssertEqual(d.info.licenseSpdx, "MIT"); XCTAssertEqual(d.latest?.tag, "v1", "a pre-release isn't the latest"); XCTAssertEqual(d.releases?.count, 2)
        XCTAssertTrue(d.readme?.contains("A nice tool.") == true, d.readme ?? ""); XCTAssertTrue(d.hints.contains { $0.text == "Published by an organization (fake)." })
        let before = asked.paths.count
        XCTAssertEqual(before, 4)
        await add.open(repo: d.info)
        XCTAssertTrue(add.isOpen); XCTAssertEqual(asked.paths.count, before)
    }

    func testAListsProjectIsShownWithoutAskingForItAgain() async throws {
        let asked = Asked(), (m, _, _) = make(asked: asked)
        var info = RepoInfo(); info.ownerLogin = "fake"; info.name = "cool"; info.fullName = "fake/cool"; info.createdAt = .now()
        await m.open(info)
        XCTAssertFalse(asked.paths.contains("/repos/fake/cool")); XCTAssertTrue(m.isOpen)
        m.close(); XCTAssertFalse(m.isOpen)
    }

    func testAMissingProjectSaysSoAndReleasesThatFailAreExplained() async throws {
        let (m, _, _) = make(asked: Asked())
        var gone = TryLaterItem(); gone.source = "github"; gone.owner = "fake"; gone.repo = "gone"
        await m.open(gone)
        guard case .failed(let text) = m.stage else { return XCTFail() }
        XCTAssertTrue(text.contains("wasn't found"), text)
        let (broken, _, _) = make(asked: Asked(), status: 500)
        var info = RepoInfo(); info.ownerLogin = "fake"; info.name = "cool"; info.fullName = "fake/cool"; info.createdAt = .now()
        await broken.open(info)
        guard case .shown(let d) = broken.stage else { return XCTFail() }
        XCTAssertEqual(d.releases, []); XCTAssertEqual(d.problem, "GitHub returned an error (500).")
    }

    func testTheWindowsHandOverToEachOther() async throws {
        let m = AppModels.blank()
        m.library.load()
        m.nav.show(.scan)
        await m.add.open("some words")
        XCTAssertEqual(m.nav.page, .discover, "words are searched for on the Discover page"); XCTAssertEqual(m.discover.showing, .search("some words"))
        await m.discover.waitUntilIdle()
        XCTAssertNotNil(m.discover.error)
    }
}
