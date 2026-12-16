import XCTest
@testable import ReleaseSyncKit

final class AppMatcherTests: XCTestCase {
    let library: [(key: String, repo: String, displayName: String?)] = [
        ("github:rxhanson/rectangle", "Rectangle", nil), ("github:example/pixel-player", "pixel-player", "Pixel Player"), ("github:fake/tool", "tool", nil)]

    func testUpdateAddressesNameTheProject() {
        XCTAssertEqual(AppMatcher.repo(inFeed: "https://github.com/owner/repo/releases.atom").map { "\($0.owner)/\($0.repo)" }, "owner/repo")
        XCTAssertEqual(AppMatcher.repo(inFeed: "https://raw.githubusercontent.com/owner/repo/main/appcast.xml").map { "\($0.owner)/\($0.repo)" }, "owner/repo")
        XCTAssertEqual(AppMatcher.repo(inFeed: "https://owner.github.io/repo/appcast.xml").map { "\($0.owner)/\($0.repo)" }, "owner/repo")
        XCTAssertNil(AppMatcher.repo(inFeed: "http://github.com/owner/repo/releases.atom"), "only https")
        XCTAssertNil(AppMatcher.repo(inFeed: "https://example.test/appcast.xml"))
        XCTAssertNil(AppMatcher.repo(inFeed: "https://github.com/owner"))
        XCTAssertNil(AppMatcher.repo(inFeed: nil))
    }

    func testAnAppIsMatchedToTheLibraryByNameOrByItsFeed() {
        XCTAssertEqual(AppMatcher.match(ScannedApp(name: "Rectangle.app", path: "/Applications/Rectangle.app"), library: library), .library(key: "github:rxhanson/rectangle"))
        XCTAssertEqual(AppMatcher.match(ScannedApp(name: "Pixel Player", path: "/x"), library: library), .library(key: "github:example/pixel-player"))
        XCTAssertEqual(AppMatcher.match(ScannedApp(name: "Whatever", path: "/x", updateFeed: "https://github.com/fake/tool/releases.atom"), library: library), .library(key: "github:fake/tool"))
        if case .feed(let ref)? = AppMatcher.match(ScannedApp(name: "Whatever", path: "/x", updateFeed: "https://github.com/someone/else/releases.atom"), library: library) { XCTAssertEqual("\(ref.owner)/\(ref.repo)", "someone/else") } else { XCTFail() }
        XCTAssertNil(AppMatcher.match(ScannedApp(name: "Unknown App", path: "/x"), library: library))
        XCTAssertNil(AppMatcher.match(ScannedApp(name: "", path: "/x"), library: library))
    }

    func testAFileRightUnderAGitHubPagesSiteNamesNoProject() {
        XCTAssertNil(AppMatcher.repo(inFeed: "https://owner.github.io/appcast.xml"))
        XCTAssertEqual(AppMatcher.repo(inFeed: "https://cdn.jsdelivr.net/gh/owner/repo@main/appcast.xml")?.key, "github:owner/repo")
        XCTAssertNil(AppMatcher.repo(inFeed: "https://github.com/sponsors/someone"))
        XCTAssertNil(AppMatcher.repo(inFeed: "https://raw.githubusercontent.com/owner/../x"))
    }

    func testElectronAppsSayWhereTheyUpdateFrom() {
        XCTAssertEqual(AppMatcher.project(inElectronUpdater: "owner: fake-labs\nrepo: 'Big-Tool'\nprovider: github\nupdaterCacheDirName: x\n")?.key, "github:fake-labs/big-tool")
        XCTAssertNil(AppMatcher.project(inElectronUpdater: "provider: generic\nurl: https://example.test\nowner: a\nrepo: b\n"))
        XCTAssertNil(AppMatcher.project(inElectronUpdater: "provider: github\nhost: git.example.test\nowner: a\nrepo: b\n"), "a company's own server")
        XCTAssertNil(AppMatcher.project(inElectronUpdater: "provider: github\nowner: ../evil\nrepo: b\n"))
    }

    func testLinksInAnInfoPlistCountButNotTheOnesAboutFileTypes() {
        let plist: [String: Any] = ["NSHumanReadableCopyright": "See https://github.com/fake-labs/tool.", "SUFeedURL": "https://example.test/a.xml", "Helper": "https://github.com/sparkle-project/Sparkle",
                                    "UTImportedTypeDeclarations": [["UTTypeReferenceURL": "https://github.com/someformat/spec"]], "Nested": ["Home": ["https://codeberg.org/fake/other"]]]
        XCTAssertEqual(AppMatcher.projects(inInfoPlist: plist).map(\.key), ["github:fake-labs/tool", "codeberg:fake/other"])
    }

    func testWellKnownAppsAreRecognisedByTheirIdentifier() {
        XCTAssertEqual(AppMatcher.match(ScannedApp(name: "AltTab", bundleId: "com.lwouis.alt-tab-macos", path: "/x"), library: []), .feed(RepoRef(source: "github", owner: "lwouis", repo: "alt-tab-macos")))
        for (id, repo) in KnownApps.table { XCTAssertEqual(repo.split(separator: "/").count, 2, id); XCTAssertEqual(id, id.lowercased()) }
    }

    func testAProjectThePersonSaidNoToIsNotSuggestedAgain() {
        let app = ScannedApp(name: "Tool", path: "/x", updateFeed: "https://github.com/someone/else/releases.atom", projects: [RepoRef(source: "github", owner: "right", repo: "one")])
        XCTAssertEqual(AppMatcher.project(of: app, except: ["github:someone/else"])?.ref.key, "github:right/one")
        XCTAssertNil(AppMatcher.project(of: app, except: ["github:someone/else", "github:right/one"]))
        XCTAssertNil(AppMatcher.match(ScannedApp(name: "tool", path: "/x"), library: library, except: ["github:fake/tool"]))
    }

    func testASecondRepositoryOfTheSameOwnerIsTheSameApp() {
        let app = ScannedApp(name: "Tool", path: "/x", updateFeed: "https://github.com/fake/tool-releases/a.xml")
        XCTAssertEqual(AppMatcher.match(app, library: library), .library(key: "github:fake/tool"))
    }

    func testHomebrewsListNamesProjectsInBothOfItsLayouts() throws {
        let new = #"{"casks":{"calm":{"url_args":["https://github.com/fake/calm/releases/download/v1/Calm.dmg"],"homepage":"https://example.test","raw_artifacts":[[":uninstall",{":quit":"org.fake.calm"}],[":app",["Calm.app"]]]},"same":{"url_args":["https://github.com/fake/same/releases/download/v1/S.dmg"],"raw_artifacts":[[":app",["Build/S.app",{":target":"Same Name.app"}]]]},"shop":{"url_args":["https://example.test/Shop.dmg"],"homepage":"https://example.test","raw_artifacts":[[":app",["Shop.app"]]]}}}"#
        let old = #"[{"token":"calm","url":"https://example.test/x.dmg","homepage":"https://github.com/fake/calm","artifacts":[{"app":["Calm.app"]},{"zap":[{"trash":"~/Library/Preferences/org.fake.calm.plist"}]}]}]"#
        func list(_ payload: String) throws -> Data { try JSONSerialization.data(withJSONObject: ["payload": payload, "signatures": []] as [String: Any]) }
        func apps() -> [ScannedApp] { [ScannedApp(name: "Calm", bundleId: "org.fake.calm", path: "/Applications/Calm.app"), ScannedApp(name: "Same", bundleId: "org.fake.same", path: "/Applications/Same Name.app"), ScannedApp(name: "Shop", path: "/Applications/Shop.app")] }
        var a = apps(); HomebrewCasks.annotate(&a, with: try list(new))
        XCTAssertEqual(a[0].homebrew?.key, "github:fake/calm"); XCTAssertNil(a[1].homebrew); XCTAssertEqual(a[1].homebrewGuess?.key, "github:fake/same", "only the file name agrees")
        XCTAssertNil(a[2].homebrewGuess)
        var b = apps(); HomebrewCasks.annotate(&b, with: try list(old)); XCTAssertEqual(b[0].homebrew?.key, "github:fake/calm")
        HomebrewCasks.annotate(&b, with: Data("broken".utf8))
    }

    func testNamesAreTidiedForSearching() {
        XCTAssertEqual(AppMatcher.cleanName("Tiny Tool 2.1 (beta)"), "Tiny Tool"); XCTAssertEqual(AppMatcher.cleanName("Tiny Tool for Mac.app"), "Tiny Tool"); XCTAssertEqual(AppMatcher.cleanName("7-Zip 26.02"), "7-Zip")
    }

    func testSearchResultsAreOnlyLikelyWhenTheMakerAgrees() {
        func repo(_ owner: String, _ name: String, stars: Int, homepage: String? = nil) -> RepoInfo { var r = RepoInfo(); r.ownerLogin = owner; r.name = name; r.fullName = owner + "/" + name; r.stars = stars; r.homepage = homepage; return r }
        let app = ScannedApp(name: "Apollo", bundleId: "com.smallco.Apollo", path: "/x")
        let results = [repo("bigteam", "apollo", stars: 90_000), repo("smallco", "apollo", stars: 120), repo("x", "apollo", stars: 3), repo("y", "unrelated", stars: 900), repo("z", "apollo-mac", stars: 40, homepage: "https://www.smallco.com/apollo")]
        let g = AppMatcher.guesses(for: app, from: results)
        XCTAssertEqual(g.map(\.info.fullName), ["smallco/apollo", "z/apollo-mac", "bigteam/apollo"]); XCTAssertEqual(g.map(\.likely), [true, false, false])
        XCTAssertEqual(AppMatcher.guesses(for: app, from: results, except: ["github:smallco/apollo"]).first?.info.fullName, "z/apollo-mac")
        XCTAssertTrue(AppMatcher.guesses(for: ScannedApp(name: "ab", path: "/x"), from: results).isEmpty)
    }
}
