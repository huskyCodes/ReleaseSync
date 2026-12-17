import XCTest
@testable import ReleaseSyncKit

/// The facts shown about a project, finding the copy already on this Mac, and the saved stars.
final class ProjectLookupTests: XCTestCase {
    let now = Timestamp(Date(timeIntervalSince1970: 1_800_000_000))

    func info(_ owner: String, _ name: String) -> RepoInfo { var i = RepoInfo(); i.ownerLogin = owner; i.name = name; i.fullName = "\(owner)/\(name)"; return i }

    // MARK: hints

    func testAYoungUnknownProjectGetsWarningsFirst() {
        var i = info("o", "new"); i.createdAt = now - Timestamp.days(5); i.stars = 2; i.fork = true
        var owner = UserInfo(); owner.login = "o"; owner.createdAt = now - Timestamp.days(9)
        XCTAssertEqual(ProjectHint.about(i, latest: nil, owner: owner, now: now).map(\.text),
                       ["This repository is only 5 days old.", "Very few people have starred it (2).", "No license is stated.", "The publisher's GitHub account is only 9 days old.", "This is a fork of another project."])
    }

    func testAnEstablishedProjectGetsGoodNews() {
        var i = info("o", "old"); i.createdAt = now - Timestamp.days(3650); i.pushedAt = now - Timestamp.days(3); i.stars = 12_400; i.licenseSpdx = "MIT"
        var rel = ReleaseInfo(); rel.assets = [AssetInfo(name: "a.dmg", url: "https://e.test/a.dmg", digest: "sha256:00")]
        var owner = UserInfo(); owner.login = "o"; owner.name = "Example Org"; owner.type = "Organization"; owner.createdAt = now - Timestamp.days(3000)
        let hints = ProjectHint.about(i, latest: rel, owner: owner, now: now)
        XCTAssertTrue(hints.allSatisfy { $0.level == .good })
        XCTAssertEqual(hints.map(\.text), ["Active for 10 years.", "Widely used (12.4k stars).", "Its downloads come with checksums ReleaseSync can verify.", "Published by an organization (Example Org)."])
    }

    func testArchivedAndStaleProjectsAreSaidSo() {
        var i = info("o", "x"); i.stars = 50; i.licenseName = "MIT"; i.archived = true; i.pushedAt = now - Timestamp.days(2000)
        XCTAssertEqual(ProjectHint.about(i, latest: nil, owner: nil, now: now).map(\.text), ["It's archived: no longer maintained."])
        i.archived = false
        XCTAssertEqual(ProjectHint.about(i, latest: nil, owner: nil, now: now).map(\.text), ["Not updated since \((now - Timestamp.days(2000)).monthAndYear)."])
        i.pushedAt = now; i.licenseName = nil; i.source = "codeberg"; i.stars = 0
        XCTAssertTrue(ProjectHint.about(i, latest: nil, owner: nil, now: now).isEmpty, "Codeberg says nothing about licenses, and its projects have few stars")
    }

    // MARK: a copy already here

    func app(_ name: String, id: String? = nil, feed: String? = nil) -> ScannedApp { ScannedApp(name: name, bundleId: id, version: "1.0", path: "/Fake/\(name).app", updateFeed: feed) }

    func testTheAppsOwnUpdateAddressSettlesIt() {
        let right = app("Something Else", feed: "https://github.com/O/Tool/releases.atom"), fork = app("Tool", feed: "https://github.com/other/tool/releases.atom")
        XCTAssertEqual(ExistingCopy.find(info("o", "tool"), downloads: [], among: [fork, right]), right)
        XCTAssertNil(ExistingCopy.find(info("o", "tool"), downloads: [], among: [fork]), "that one belongs to another project")
    }

    func testNamesAreMatchedWithoutTheWordsThatSayWhatItIsFor() {
        let alt = app("AltTab", id: "com.example.alt-tab-macos"), zen = app("Zen", id: "app.example.zen"), tool = app("Other", id: "org.example.tool"), desktop = app("Desktop Helper", id: "com.example.desktop")
        let all = [desktop, alt, zen, tool]
        XCTAssertEqual(ExistingCopy.find(info("someone", "alt-tab-macos"), downloads: [], among: all), alt)
        XCTAssertEqual(ExistingCopy.find(info("zen-browser", "desktop"), downloads: [AssetInfo(name: "zen.macos-universal.dmg", url: "")], among: all), zen, "named by its download, not by the word desktop")
        XCTAssertEqual(ExistingCopy.find(info("someone", "tool"), downloads: [AssetInfo(name: "Tool-2.1.0-arm64.dmg", url: "")], among: all), tool, "by the end of its bundle id")
        XCTAssertNil(ExistingCopy.find(info("someone", "desktop"), downloads: [], among: all), "a word that names nothing matches nothing")
        XCTAssertNil(ExistingCopy.find(info("someone", "altitude"), downloads: [], among: all))
        let renamed = ScannedApp(name: "Our own name for it", bundleId: "eu.exelban.Stats", path: "/Applications/X.app")
        XCTAssertEqual(ExistingCopy.find(info("exelban", "stats"), downloads: [], among: [renamed]), renamed, "a well-known app is known by its bundle id")
    }

    // MARK: stars

    func testUserNamesAreCleanedUp() {
        for t in ["someone", " @someone ", "https://github.com/someone", "github.com/someone?tab=stars", "https://www.github.com/someone/stars"] { XCTAssertEqual(StarsStore.cleanUser(t), "someone", t) }
        for t in ["", "  ", "two words", "../etc", "a%2Fb"] { XCTAssertNil(StarsStore.cleanUser(t), t) }
    }

    func testStarsAreReadPageByPageNewestFirstAndKept() async throws {
        let web = FakeWeb()
        web.answer = { r in
            let page = Int(URLComponents(url: r.url!, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "page" }!.value!)!
            let count = page == 1 ? 100 : 3
            let items = (0..<count).map { #"{"starred_at":"2026-01-\#(String(format: "%02d", page == 1 ? 1 : 20 + $0))T00:00:00Z","repo":{"full_name":"o/p\#(page)-\#($0)","name":"p\#(page)-\#($0)","owner":{"login":"o"},"language":"Swift","topics":["media"]}}"# }
            return reply(200, "[" + items.joined(separator: ",") + "]")
        }
        let blobs = MemoryBlobStore()
        let store = StarsStore(client: SourceClient(send: web.send), blobs: blobs, pause: {})
        let n = try await store.sync("someone")
        XCTAssertEqual(n, 103); XCTAssertEqual(web.requests.count, 2)
        let again = await StarsStore(client: SourceClient(send: web.send), blobs: blobs).stars()
        XCTAssertEqual(again.user, "someone"); XCTAssertEqual(again.items.count, 103); XCTAssertEqual(again.items.first?.repo.name, "p2-2"); XCTAssertEqual(web.requests.count, 2, "read from what was kept")
        XCTAssertEqual(StarsStore.filter(again.items, "p2-").count, 3); XCTAssertEqual(StarsStore.filter(again.items, "swift").count, 103)
        XCTAssertEqual(StarsStore.filter(again.items, "medi").count, 103); XCTAssertTrue(StarsStore.filter(again.items, "swif").isEmpty, "a language has to be typed in full")
    }

    func testAFailedSyncKeepsWhatWasThere() async throws {
        let web = FakeWeb()
        web.answer = { _ in reply(200, #"[{"repo":{"full_name":"o/a","name":"a","owner":{"login":"o"}}}]"#) }
        let store = StarsStore(client: SourceClient(send: web.send), pause: {})
        _ = try await store.sync("someone")
        web.answer = { _ in reply(404) }
        do { _ = try await store.sync("nobody"); XCTFail() } catch {}
        let kept = await store.stars()
        XCTAssertEqual(kept.user, "someone"); XCTAssertEqual(kept.items.count, 1)
    }
}
