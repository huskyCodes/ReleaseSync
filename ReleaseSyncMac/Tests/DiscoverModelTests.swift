import ReleaseSyncKit
import XCTest
@testable import ReleaseSync

@MainActor
final class DiscoverModelTests: XCTestCase {
    func defaults() -> UserDefaults { UserDefaults(suiteName: "ReleaseSyncTests-" + UUID().uuidString)! }

    /// A GitHub with `count` projects per search, where every project whose name ends in "-mac" ships a .dmg.
    func send(count: Int = 8, remaining: Int = 4000, asked: Asked = Asked()) -> HTTPSend {
        return { r in
            asked.add(r.url!.path)
            let headers = ["x-ratelimit-remaining": String(remaining), "x-ratelimit-limit": "5000"]
            if r.url!.path == "/search/repositories" {
                let items = (0..<count).map { i -> String in
                    let name = "proj\(i)" + (i % 2 == 0 ? "-mac" : "-win")
                    return #"{"full_name":"o/\#(name)","name":"\#(name)","owner":{"login":"o"},"description":"d","stargazers_count":\#(1000 - i)}"#
                }
                return reply(200, #"{"items":[\#(items.joined(separator: ","))]}"#, headers: ["x-ratelimit-resource": "search"])
            }
            if r.url!.path.hasSuffix("/releases") {
                let mac = r.url!.path.contains("-mac")
                return reply(200, mac ? #"[{"tag_name":"v1","assets":[{"name":"A.dmg","browser_download_url":"https://e.test/A.dmg"}]}]"# : #"[{"tag_name":"v1","assets":[{"name":"A.exe","browser_download_url":"https://e.test/A.exe"}]}]"#, headers: headers)
            }
            return reply(404)
        }
    }

    func make(token: String? = "t", count: Int = 8, remaining: Int = 4000, prefs: ViewPrefs? = nil, asked: Asked = Asked()) async -> (DiscoverModel, ViewPrefs, RateMeter) {
        let client = SourceClient(token: token, send: send(count: count, remaining: remaining, asked: asked), sleep: { _ in })
        let prefs = prefs ?? ViewPrefs(defaults: defaults())
        let meter = RateMeter()
        if remaining < 1500 { await client.setToken(token); _ = try? await client.search("warm", sort: "stars", perPage: 1); _ = try? await client.releases(source: "github", owner: "o", repo: "x", etag: nil); await meter.update(from: client) }
        return (DiscoverModel(client: client, prefs: prefs, meter: meter), prefs, meter)
    }

    func testFullModePreparesTheOtherTabsAndLightDoesNot() async throws {
        let full = Asked()
        let (m, prefs, _) = await make(asked: full)
        prefs.discoverCategory = "media"; prefs.discoverMode = .popular; prefs.discoverLight = false; prefs.discoverMacOnly = false
        m.prefetchPause = .milliseconds(5)
        m.load(); await m.waitUntilIdle()
        let afterFirst = full.paths.filter { $0 == "/search/repositories" }.count
        for _ in 0..<400 where full.paths.filter({ $0 == "/search/repositories" }).count == afterFirst { try await Task.sleep(for: .milliseconds(10)) }
        m.stopPrefetch()
        let afterPrefetch = full.paths.filter { $0 == "/search/repositories" }.count
        XCTAssertGreaterThan(afterPrefetch, afterFirst, "the other tabs were fetched ahead")

        let light = Asked()
        let (l, lightPrefs, _) = await make(asked: light)
        lightPrefs.discoverCategory = "media"; lightPrefs.discoverMode = .popular; lightPrefs.discoverLight = true; lightPrefs.discoverMacOnly = false
        l.load(); await l.waitUntilIdle(); await l.waitForPrefetch()
        XCTAssertEqual(light.paths.filter { $0 == "/search/repositories" }.count, 4, "light mode asks only for the tab you are looking at")
        XCTAssertEqual(l.items.count, 8)
    }

    func testNoPreparingAheadWithoutATokenOrWhenAllowanceIsModerate() async throws {
        for (token, remaining) in [(String?.none, 4000), ("t", 1200)] {
            let asked = Asked()
            let (m, prefs, _) = await make(token: token, remaining: remaining, asked: asked)
            prefs.discoverCategory = "media"; prefs.discoverMode = .popular; prefs.discoverLight = false; prefs.discoverMacOnly = false
            m.load(); await m.waitUntilIdle()
            let first = asked.paths.filter { $0 == "/search/repositories" }.count
            await m.waitForPrefetch()
            XCTAssertEqual(asked.paths.filter { $0 == "/search/repositories" }.count, first, "token \(token ?? "none"), \(remaining) left")
        }
    }

    func testOnlyProjectsWithMacDownloadsAreShownAndRanked() async throws {
        let (m, _, _) = await make()
        m.load(); await m.waitUntilIdle()
        XCTAssertNil(m.error)
        XCTAssertFalse(m.items.isEmpty)
        XCTAssertTrue(m.items.allSatisfy { $0.repo.name.hasSuffix("-mac") }, "the Windows-only ones are hidden")
        XCTAssertTrue(m.items.allSatisfy { $0.hasMacBuild == true })
        XCTAssertEqual(m.items.map(\.rank), Array(1...m.items.count))
        XCTAssertFalse(m.isBusy)
        XCTAssertTrue(m.status.contains("movement arrows appear on your next visit"), m.status)
    }

    func testTurningTheFilterOffShowsEverythingWithoutAskingAboutMacDownloads() async throws {
        let asked = Asked()
        let (m, prefs, _) = await make(asked: asked)
        prefs.discoverMacOnly = false
        m.load(); await m.waitUntilIdle()
        XCTAssertEqual(m.items.count, 8)
        XCTAssertFalse(asked.paths.contains { $0.hasSuffix("/releases") })
    }

    func testWithoutATokenThereIsNoMacCheck() async throws {
        let (m, prefs, _) = await make(token: nil)
        prefs.discoverCategory = "media"          // few enough searches to go out at once without a token
        m.load(); await m.waitUntilIdle()
        XCTAssertEqual(m.items.count, 8, "everything is shown rather than spending 60 requests an hour on checks")
    }

    func testRunningLowPausesTheMacCheck() async throws {
        let (m, _, meter) = await make(remaining: 100)
        XCTAssertTrue(meter.isTight)
        m.load(); await m.waitUntilIdle()
        XCTAssertEqual(m.items.count, 8)
        XCTAssertTrue(m.status.contains("Mac check paused"), m.status)
    }

    func testHandPickedListsAreNeverFiltered() async throws {
        let (m, prefs, _) = await make()
        prefs.discoverMode = .featured
        m.load(); await m.waitUntilIdle()
        XCTAssertEqual(m.items.count, 8)
        XCTAssertEqual(m.items.filter { $0.hasMacBuild == true }.count, 4, "but the ones with Mac downloads are marked")
        XCTAssertEqual(m.items.filter { $0.hasMacBuild == false }.count, 4)
    }

    func testLightModeShowsFewerAndLoadMoreAddsTheRest() async throws {
        let (m, prefs, _) = await make(count: 40)
        prefs.discoverMacOnly = false
        prefs.discoverLight = true
        m.load(); await m.waitUntilIdle()
        XCTAssertEqual(m.items.count, 15)
        XCTAssertTrue(m.canLoadMore)
        m.loadMore(); await m.waitUntilIdle()
        XCTAssertEqual(m.items.count, 30)
        prefs.discoverLight = false
        let (full, fullPrefs, _) = await make(count: 40)
        fullPrefs.discoverMacOnly = false
        full.load(); await full.waitUntilIdle()
        XCTAssertEqual(full.items.count, 36)
    }

    func testChoicesAreRememberedAndSwitchingReloads() async throws {
        let (m, prefs, _) = await make()
        m.setMode(.popular); await m.waitUntilIdle()
        m.setCategory("media"); await m.waitUntilIdle()
        XCTAssertEqual(prefs.discoverMode, .popular); XCTAssertEqual(prefs.discoverCategory, "media")
        XCTAssertFalse(m.items.isEmpty)
        let again = ViewPrefs(defaults: UserDefaults(suiteName: "ReleaseSyncTests-x-" + UUID().uuidString)!)
        XCTAssertEqual(again.discoverMode, .trending, "a fresh start")
    }

    func testAProblemIsShownInPlainWords() async throws {
        let client = SourceClient(token: "t", send: { _ in reply(500) }, sleep: { _ in })
        let m = DiscoverModel(client: client, prefs: ViewPrefs(defaults: defaults()), meter: RateMeter())
        m.load(); await m.waitUntilIdle()
        XCTAssertEqual(m.error, "GitHub returned an error (500).")
        XCTAssertTrue(m.items.isEmpty); XCTAssertFalse(m.isBusy)
    }

    // MARK: searching, developers and stars

    /// 30 results in two pages, a developer with 31 projects (one a fork), and 3 stars.
    func people(asked: Asked = Asked(), profile: Int = 200) -> HTTPSend {
        { r in
            asked.add(r.url!.path + (r.url!.query.map { "?" + $0 } ?? ""))
            let page = URLComponents(url: r.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "page" }?.value.flatMap { Int($0) } ?? 1
            func repo(_ name: String, fork: Bool = false) -> String { #"{"full_name":"o/\#(name)","name":"\#(name)","owner":{"login":"o"},"stargazers_count":5,"language":"Swift","fork":\#(fork)}"# }
            switch r.url!.path {
            case "/search/repositories": return reply(200, #"{"total_count":30,"items":["# + (page == 1 ? 0..<24 : 24..<30).map { repo("r\($0)") }.joined(separator: ",") + "]}", headers: ["x-ratelimit-resource": "search"])
            case "/users/o": return profile == 200 ? reply(200, #"{"login":"o","name":"Olive","public_repos":31}"#) : reply(profile)
            case "/users/o/repos": return reply(200, "[" + (page == 1 ? 0..<30 : 30..<31).map { repo("p\($0)", fork: $0 == 3) }.joined(separator: ",") + "]")
            case "/users/o/starred": return reply(200, "[" + ["a", "b", "c"].enumerated().map { #"{"starred_at":"2026-01-0\#($0 + 1)T00:00:00Z","repo":\#(repo($1))}"# }.joined(separator: ",") + "]")
            case "/users/empty/starred": return reply(200, "[]")
            default: return reply(404)
            }
        }
    }

    func browser(asked: Asked = Asked(), profile: Int = 200, token: String? = nil, starBlobs: BlobStore? = nil) -> (DiscoverModel, ViewPrefs) {
        let prefs = ViewPrefs(defaults: defaults())
        prefs.discoverMode = .starred          // going back to browsing then asks for nothing
        return (DiscoverModel(client: SourceClient(token: token, send: people(asked: asked, profile: profile), sleep: { _ in }), prefs: prefs, meter: RateMeter(), starBlobs: starBlobs), prefs)
    }

    func testASearchShowsItsResultsPageByPage() async throws {
        let asked = Asked(), (m, _) = browser(asked: asked)
        var wentToPage = 0
        m.showPage = { wentToPage += 1 }
        m.search("media player"); await m.waitUntilIdle()
        XCTAssertEqual(m.showing, .search("media player")); XCTAssertEqual(wentToPage, 1)
        XCTAssertEqual(m.items.count, 24); XCTAssertEqual(m.total, 30); XCTAssertTrue(m.canLoadMore)
        m.loadMore(); await m.waitUntilIdle()
        XCTAssertEqual(m.items.count, 30); XCTAssertFalse(m.canLoadMore)
        XCTAssertFalse(asked.paths[0].contains("sort="), "GitHub's best match")
        m.setSearchSort(.updated); await m.waitUntilIdle()
        XCTAssertTrue(asked.paths.last!.contains("sort=updated")); XCTAssertEqual(m.items.count, 24)
        m.backToBrowse()
        XCTAssertEqual(m.showing, .browse); XCTAssertEqual(m.total, 0)
        await m.waitUntilIdle()
    }

    func testPickingAProjectForAnAppOnThisMacIsRememberedUntilGoingBack() async throws {
        let (m, _) = browser()
        let app = ScannedApp(name: "Odd", path: "/Fake/Odd.app")
        m.search("Odd", for: app); await m.waitUntilIdle()
        XCTAssertEqual(m.choosingFor, app)
        m.showOwner(source: "github", login: "o"); await m.waitUntilIdle()
        XCTAssertEqual(m.choosingFor, app, "looking at the developer is part of choosing")
        m.backToBrowse(); await m.waitUntilIdle()
        XCTAssertNil(m.choosingFor)
    }

    func testADevelopersPageShowsWhoTheyAreAndTheirOwnProjects() async throws {
        let (m, _) = browser()
        m.showOwner(source: "github", login: "o"); await m.waitUntilIdle()
        XCTAssertEqual(m.profile?.displayName, "Olive"); XCTAssertEqual(m.items.count, 29, "forks are left out"); XCTAssertTrue(m.canLoadMore)
        m.loadMore(); await m.waitUntilIdle()
        XCTAssertEqual(m.items.count, 30); XCTAssertFalse(m.canLoadMore)

        let (hidden, _) = browser(profile: 404)
        hidden.showOwner(source: "github", login: "o"); await hidden.waitUntilIdle()
        XCTAssertNil(hidden.profile); XCTAssertEqual(hidden.items.count, 29, "the projects are shown even without the profile")

        let (elsewhere, _) = browser()
        var said = ""
        elsewhere.say = { t, _ in said = t }
        elsewhere.showOwner(source: "codeberg", login: "o")
        XCTAssertEqual(said, "Developer pages are only available for GitHub projects."); XCTAssertEqual(elsewhere.showing, .browse)
    }

    func testStarsAreSyncedWithoutATokenKeptAndFiltered() async throws {
        let blobs = MemoryBlobStore(), (m, prefs) = browser(starBlobs: blobs)
        m.typingPause = .zero
        m.load(); await m.waitUntilIdle()
        XCTAssertTrue(m.notice?.hasPrefix("Enter your GitHub username") == true); XCTAssertNil(m.error)
        var said: [String] = []
        m.say = { t, _ in said.append(t) }
        m.syncStars()
        XCTAssertEqual(said, ["Type your GitHub username first"])
        prefs.starsUser = "https://github.com/o"
        m.syncStars(); await m.waitUntilIdle()
        XCTAssertEqual(prefs.starsUser, "o"); XCTAssertEqual(m.items.map(\.repo.name), ["c", "b", "a"], "newest first"); XCTAssertNotNil(m.items[0].starredAt)
        XCTAssertTrue(m.status.hasPrefix("3 stars  ·  synced"), m.status); XCTAssertEqual(said.last, "Synced 3 starred projects")
        m.setStarsQuery("o/b"); await m.waitUntilIdle()
        XCTAssertEqual(m.items.map(\.repo.name), ["b"]); XCTAssertTrue(m.status.hasPrefix("1 of 3 stars"))
        m.setStarsQuery("zzz"); await m.waitUntilIdle()
        XCTAssertEqual(m.notice, "Nothing matches that filter.")

        let asked = Asked(), (again, p2) = browser(asked: asked, starBlobs: blobs)
        p2.discoverMode = .starred
        again.appeared(); await again.waitUntilIdle()
        XCTAssertEqual(again.items.count, 3); XCTAssertEqual(p2.starsUser, "o"); XCTAssertTrue(asked.paths.isEmpty, "kept from last time")
        p2.starsUser = "empty"
        again.syncStars(); await again.waitUntilIdle()
        XCTAssertEqual(again.notice, "No starred projects found for that account.")
    }

    func testRunningOutOfRequestsIsToldApartFromOtherProblems() async throws {
        let client = SourceClient(send: { _ in reply(403, "{}", headers: ["x-ratelimit-remaining": "0", "x-ratelimit-limit": "60"]) }, sleep: { _ in })
        let m = DiscoverModel(client: client, prefs: ViewPrefs(defaults: defaults()), meter: RateMeter())
        m.showOwner(source: "github", login: "o"); await m.waitUntilIdle()
        XCTAssertTrue(m.limitReached); XCTAssertNotNil(m.error); XCTAssertFalse(m.hasToken)
    }

    func testDemoNeverAsksAnything() async throws {
        let asked = Asked()
        let client = SourceClient(send: { asked.add($0.url!.path); return reply(500) })
        let m = DiscoverModel(showing: [DiscoverItem(RepoInfo())], client: client, prefs: ViewPrefs(defaults: defaults()), meter: RateMeter())
        m.load(force: true); m.appeared(); m.loadMore()
        await m.waitUntilIdle()
        XCTAssertTrue(asked.paths.isEmpty)
        XCTAssertEqual(m.items.count, 1)
    }

    func testPreferencesFallBackOnUnknownValues() {
        let d = defaults()
        d.set("Sideways", forKey: "DiscoverMode"); d.set("nope", forKey: "DiscoverCategory")
        let p = ViewPrefs(defaults: d)
        XCTAssertEqual(p.discoverMode, .trending); XCTAssertEqual(p.discoverCategory, "all"); XCTAssertTrue(p.discoverMacOnly); XCTAssertFalse(p.discoverLight)
    }
}
