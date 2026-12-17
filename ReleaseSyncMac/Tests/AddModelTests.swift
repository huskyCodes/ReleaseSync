import ReleaseSyncKit
import XCTest
@testable import ReleaseSync

@MainActor
final class AddModelTests: XCTestCase {
    func send(asked: Asked = Asked()) -> HTTPSend {
        { r in
            asked.add(r.url!.path)
            let headers = ["x-ratelimit-remaining": "4000", "x-ratelimit-limit": "5000"]
            switch r.url!.path {
            case "/repos/fake/cool": return reply(200, #"{"full_name":"fake/cool","name":"cool","owner":{"login":"fake"},"description":"A cool tool","stargazers_count":500,"language":"Swift"}"#, headers: headers)
            case "/repos/fake/cool/releases":
                return reply(200, #"[{"tag_name":"v1.0","published_at":"2026-01-01T00:00:00Z","assets":[{"name":"Cool-1.0-universal.dmg","size":1000,"browser_download_url":"https://e.test/Cool-1.0-universal.dmg"},{"name":"Cool-1.0-setup.exe","browser_download_url":"https://e.test/Cool-1.0-setup.exe"}]}]"#, headers: headers)
            case "/repos/fake/winonly": return reply(200, #"{"full_name":"fake/winonly","name":"winonly","owner":{"login":"fake"},"stargazers_count":3}"#, headers: headers)
            case "/repos/fake/winonly/releases": return reply(200, #"[{"tag_name":"v1","assets":[{"name":"W.exe","browser_download_url":"https://e.test/W.exe"}]}]"#, headers: headers)
            case "/repos/fake/other": return reply(200, #"{"full_name":"fake/other","name":"other","owner":{"login":"fake"}}"#, headers: headers)
            case "/repos/fake/other/releases": return reply(200, "[]", headers: headers)
            case "/search/repositories": return reply(200, #"{"items":[{"full_name":"fake/cool","name":"cool","owner":{"login":"fake"},"stargazers_count":500}]}"#, headers: ["x-ratelimit-resource": "search"])
            default: return reply(404)
            }
        }
    }

    struct Rig { let add: AddModel; let library: LibraryModel; let install: InstallModel; let toasts: Toasts }

    /// Everything in temporary folders: no test touches the real library, the real record of installed apps or the Applications folder.
    func rig(asked: Asked = Asked(), token: String? = "fake-token", send: HTTPSend? = nil) async throws -> Rig {
        let library = LibraryModel(secrets: MemorySecrets(), store: temporaryStore(), client: SourceClient(token: token, send: send ?? self.send(asked: asked), sleep: { _ in }))
        library.load()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RSAdd-" + UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let installer = MacInstaller(paths: InstallPaths(applications: root.appendingPathComponent("Applications"), backups: root.appendingPathComponent("Backups"), downloads: root.appendingPathComponent("Downloads")),
                                     store: InstallStore(url: root.appendingPathComponent("installs.json")), downloader: LocalDownloader())
        let log = ActivityLog(), toasts = Toasts(), install = InstallModel(installer: installer, log: log, toasts: toasts)
        return Rig(add: AddModel(library: library, install: install, toasts: toasts, log: log), library: library, install: install, toasts: toasts)
    }

    func preview(_ r: Rig, file: StaticString = #filePath, line: UInt = #line) throws -> AddModel.Preview {
        guard case .preview(let p) = r.add.stage else { XCTFail("\(r.add.stage)", file: file, line: line); throw XCTSkip() }
        return p
    }

    func testALinkShowsWhatTheProjectOffersForTheMac() async throws {
        let r = try await rig()
        await r.add.open("https://github.com/fake/cool")
        guard case .preview(let p) = r.add.stage else { return XCTFail("\(r.add.stage)") }
        XCTAssertEqual(p.info.fullName, "fake/cool"); XCTAssertEqual(p.latest?.tag, "v1.0")
        XCTAssertEqual(p.chosen?.name, "Cool-1.0-universal.dmg"); XCTAssertEqual(p.choices.map(\.name), ["Cool-1.0-universal.dmg"])
        XCTAssertFalse(p.inLibrary); XCTAssertTrue(r.add.installNow)
    }

    func testAProjectWithNothingForTheMacCanStillBeAddedButNotInstalled() async throws {
        let r = try await rig()
        await r.add.open("fake/winonly")
        guard case .preview(let p) = r.add.stage else { return XCTFail() }
        XCTAssertNil(p.chosen); XCTAssertFalse(r.add.installNow)
    }

    func testAddingSavesItToTheLibraryAndTheFile() async throws {
        let r = try await rig()
        await r.add.open("fake/cool")
        r.add.installNow = false
        await r.add.add()
        XCTAssertEqual(r.add.stage, .closed)
        XCTAssertEqual(r.library.apps.map(\.key), ["github:fake/cool"])
        XCTAssertEqual(r.library.store.load()?.apps.map(\.key), ["github:fake/cool"])
        XCTAssertEqual(r.library.releases["github:fake/cool"]?.latestTag, "v1.0", "its releases were looked at straight away")
    }

    func testWordsAreSearchedForOnTheDiscoverPageAndAResultOpensItsPreview() async throws {
        let r = try await rig()
        var searched: [String] = []
        r.add.searchDiscover = { text, app in searched.append(text); XCTAssertNil(app) }
        await r.add.open("cool tool")
        XCTAssertEqual(searched, ["cool tool"]); XCTAssertFalse(r.add.isOpen)
        let found = try await r.library.sourceClient.searchPage("cool tool", page: 1).items
        await r.add.open(repo: found[0])
        XCTAssertEqual(try preview(r).info.fullName, "fake/cool")
    }

    func testALinkToADeveloperShowsTheirProjects() async throws {
        let r = try await rig()
        var shown: [String] = []
        r.add.showOwner = { shown.append($0 + ":" + $1) }
        await r.add.open("https://github.com/fake")
        XCTAssertEqual(shown, ["github:fake"]); XCTAssertFalse(r.add.isOpen)
    }

    func testAProjectThatIsAlreadyInTheLibraryIsSaidSoAndNotAddedTwice() async throws {
        let r = try await rig()
        await r.add.open("fake/cool"); r.add.installNow = false; await r.add.add()
        await r.add.open("fake/cool")
        guard case .preview(let p) = r.add.stage else { return XCTFail() }
        XCTAssertTrue(p.inLibrary)
        await r.add.add()
        XCTAssertEqual(r.library.apps.count, 1)
    }

    func testAMissingProjectGivesAPlainMessage() async throws {
        let r = try await rig()
        await r.add.open("fake/nothing-here")
        guard case .failed(let m) = r.add.stage else { return XCTFail() }
        XCTAssertFalse(m.isEmpty)
    }

    func testSavingForLater() async throws {
        let r = try await rig()
        var info = RepoInfo(); info.source = "github"; info.ownerLogin = "fake"; info.name = "cool"; info.fullName = "fake/cool"
        await r.add.saveForLater(info)
        XCTAssertEqual(r.library.tryLater.map(\.repo), ["cool"])
        await r.add.open(r.library.tryLater[0])
        guard case .preview = r.add.stage else { return XCTFail() }
        r.add.installNow = false; await r.add.add()
        XCTAssertTrue(r.library.tryLater.isEmpty, "adding it takes it off the list"); XCTAssertEqual(r.library.apps.count, 1)
    }

    // MARK: the app is already on this Mac

    let coolApp = ScannedApp(name: "Cool", bundleId: "test.fake.cool", version: "0.9", path: "/Fake/Applications/Cool.app")

    func testACopyAlreadyOnThisMacIsKeptInsteadOfInstallingASecondOne() async throws {
        let asked = Asked(), r = try await rig(asked: asked, token: nil)          // no token, no account, no sync
        r.add.findApps = { [coolApp] in [ScannedApp(name: "Unrelated", path: "/Fake/Applications/Unrelated.app"), coolApp] }
        await r.add.open("fake/cool")
        let p = try preview(r)
        XCTAssertEqual(r.add.copy, coolApp); XCTAssertTrue(r.add.haveIt); XCTAssertTrue(r.add.copyWasFound)
        XCTAssertFalse(r.add.canInstall(p), "nothing is downloaded while the copy is kept")
        let before = asked.paths.count
        await r.add.add()
        XCTAssertEqual(r.install.records["github:fake/cool"]?.bundlePath, coolApp.path); XCTAssertEqual(r.install.records["github:fake/cool"]?.version, "0.9")
        XCTAssertEqual(asked.paths.count, before, "what the window showed is used, so adding asks for nothing more")
        XCTAssertEqual(r.library.releases["github:fake/cool"]?.latestTag, "v1.0"); XCTAssertEqual(r.library.releases["github:fake/cool"]?.meta?.stars, 500)
        XCTAssertFalse(r.toasts.items.contains { $0.kind == .error || $0.kind == .warn })
    }

    func testTheFoundAppCanBeTurnedDown() async throws {
        let r = try await rig()
        r.add.findApps = { [coolApp] in [coolApp] }
        await r.add.open("fake/cool")
        r.add.dismissCopy()
        XCTAssertNil(r.add.copy); XCTAssertFalse(r.add.haveIt); XCTAssertTrue(r.add.canInstall(try preview(r)))
        r.add.installNow = false
        await r.add.add()
        XCTAssertEqual(r.library.apps.count, 1); XCTAssertTrue(r.install.records.isEmpty)
    }

    func testPointingAtTheAppReadsItsVersion() async throws {
        let r = try await rig(), dir = FileManager.default.temporaryDirectory.appendingPathComponent("RSPoint-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appendingPathComponent("Renamed.app")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try (["CFBundleIdentifier": "test.x", "CFBundleName": "Renamed", "CFBundleShortVersionString": "1.0"] as NSDictionary).write(to: app.appendingPathComponent("Contents/Info.plist"))
        await r.add.open("fake/cool")
        await r.add.useCopy(at: dir)
        XCTAssertNil(r.add.copy, "a plain folder isn't an app"); XCTAssertEqual(r.toasts.items.last?.kind, .warn)
        await r.add.useCopy(at: app)
        XCTAssertEqual(r.add.copy?.version, "1.0"); XCTAssertTrue(r.add.haveIt)
        await r.add.add()
        XCTAssertEqual(r.install.records["github:fake/cool"]?.version, "v1.0", "matched to the release it is")
    }

    func testAnAppFromScanMacKeepsItsLinkThroughASearch() async throws {
        let r = try await rig()
        let odd = ScannedApp(name: "Odd Name", version: "1.0", path: "/Fake/Applications/Odd Name.app")
        var handed: ScannedApp?, picked = 0
        r.add.searchDiscover = { handed = $1 }
        r.add.picked = { picked += 1 }
        await r.add.open("Odd Name", existing: odd)
        XCTAssertEqual(handed, odd); XCTAssertFalse(r.add.isOpen)
        let found = try await r.library.sourceClient.searchPage("Odd Name", page: 1).items
        await r.add.open(repo: found[0], existing: handed)
        XCTAssertEqual(r.add.copy, odd); XCTAssertTrue(r.add.haveIt); XCTAssertFalse(r.add.copyWasFound)
        await r.add.add()
        XCTAssertEqual(r.install.records["github:fake/cool"]?.bundlePath, odd.path); XCTAssertEqual(picked, 1)
    }

    func testAnAppAlreadyInTheLibraryCanStillBeLinkedToTheCopyHere() async throws {
        let asked = Asked(), r = try await rig(asked: asked)
        await r.add.open("fake/cool"); r.add.installNow = false; await r.add.add()
        let before = asked.paths.count
        await r.add.open("https://github.com/Fake/Cool", existing: coolApp)
        XCTAssertTrue(try preview(r).inLibrary); XCTAssertEqual(asked.paths.count, before, "everything is known already")
        await r.add.keepCopyForLibraryApp()
        XCTAssertEqual(r.install.records["github:fake/cool"]?.bundlePath, coolApp.path); XCTAssertEqual(r.library.apps.count, 1); XCTAssertFalse(r.add.isOpen)
    }

    // MARK: versions, options and things going wrong

    let many: HTTPSend = { r in
        switch r.url!.path {
        case "/repos/fake/many": return reply(200, #"{"full_name":"fake/many","name":"many","owner":{"login":"fake"},"stargazers_count":9,"created_at":"2020-01-01T00:00:00Z","license":{"spdx_id":"MIT","name":"MIT"}}"#)
        case "/repos/fake/many/releases":
            func rel(_ tag: String, _ day: Int, pre: Bool = false) -> String {
                #"{"tag_name":"\#(tag)","prerelease":\#(pre),"published_at":"2026-01-0\#(day)T00:00:00Z","assets":[{"name":"Many-\#(tag)-arm64.dmg","browser_download_url":"https://e.test/a.dmg"},{"name":"Many-\#(tag)-universal.zip","browser_download_url":"https://e.test/a.zip"}]}"#
            }
            return reply(200, "[" + [rel("2.0-beta", 5, pre: true), rel("1.1", 4), rel("1.0", 3)].joined(separator: ",") + "]")
        case "/repos/fake/empty", "/repos/fake/onlybeta": let n = r.url!.lastPathComponent; return reply(200, #"{"full_name":"fake/\#(n)","name":"\#(n)","owner":{"login":"fake"}}"#)
        case "/repos/fake/empty/releases": return reply(200, "[]")
        case "/repos/fake/onlybeta/releases": return reply(200, #"[{"tag_name":"0.1-beta","prerelease":true,"assets":[]}]"#)
        case "/repos/fake/empty/commits/main": return reply(200, #"{"sha":"0123456789abcdef0123456789abcdef01234567","commit":{"message":"m","committer":{"date":"2026-01-01T00:00:00Z"}}}"#)
        case "/users/fake": return reply(200, #"{"login":"fake","name":"Fake Org","type":"Organization"}"#)
        default: return reply(404)
        }
    }

    func testPickingAVersionAFileAndPreReleases() async throws {
        let r = try await rig(send: many)
        await r.add.open("fake/many")
        var p = try preview(r)
        XCTAssertEqual(p.release?.tag, "1.1"); XCTAssertNil(p.asset); XCTAssertEqual(p.chosen, p.automatic)
        r.add.chooseVersion("1.0"); p = try preview(r)
        XCTAssertEqual(p.release?.tag, "1.0"); XCTAssertEqual(p.tag, "1.0")
        r.add.chooseVersion("1.1"); XCTAssertNil(try preview(r).tag, "the newest one is the default, not a choice to remember")
        r.add.setIncludePrereleases(true); p = try preview(r)
        XCTAssertEqual(p.latest?.tag, "2.0-beta")
        let other = try XCTUnwrap(p.choices.first { $0 != p.automatic })
        r.add.choose(other); r.add.group = "My group"; r.add.installNow = false
        await r.add.add()
        let app = try XCTUnwrap(r.library.apps.first)
        XCTAssertTrue(app.includePrereleases); XCTAssertEqual(app.group, "My group"); XCTAssertEqual(app.assetPattern, AddModel.assetPattern(for: other.name))
    }

    func testFactsAboutTheProjectFollowTheSetting() async throws {
        let r = try await rig(send: many)
        await r.add.open("fake/many")
        XCTAssertTrue(r.add.hints.contains { $0.text.hasPrefix("Active for") }); XCTAssertTrue(r.add.hints.contains { $0.text == "Published by an organization (Fake Org)." })
        r.add.showsHints = { false }
        await r.add.open("fake/many")
        XCTAssertTrue(r.add.hints.isEmpty)
    }

    func testAProjectWithoutReleasesCanFollowItsSourceCode() async throws {
        let r = try await rig(send: many)
        await r.add.open("fake/empty")
        XCTAssertNil(try preview(r).release)
        r.add.followSource = true
        await r.add.add()
        XCTAssertEqual(r.library.apps.first?.trackSource, true)
        XCTAssertEqual(r.library.releases["github:fake/empty"]?.latestTag, "main@0123456")
    }

    func testAProjectWithOnlyPreReleasesFollowsThem() async throws {
        let r = try await rig(send: many)
        await r.add.open("fake/onlybeta")
        XCTAssertTrue(try preview(r).includePrereleases); XCTAssertEqual(try preview(r).latest?.tag, "0.1-beta")
    }

    func testRunningOutOfRequestsIsNotADeadEnd() async throws {
        let r = try await rig(token: nil, send: { _ in reply(403, "{}", headers: ["x-ratelimit-remaining": "0", "x-ratelimit-limit": "60"]) })
        await r.add.open("fake/cool", existing: coolApp)
        guard case .failed(let text) = r.add.stage else { return XCTFail("\(r.add.stage)") }
        XCTAssertTrue(text.contains("token"), text); XCTAssertTrue(r.add.limitReached); XCTAssertTrue(r.add.canAddAnyway)
        await r.add.addAnyway()
        XCTAssertEqual(r.library.apps.map(\.key), ["github:fake/cool"]); XCTAssertEqual(r.install.records["github:fake/cool"]?.bundlePath, coolApp.path); XCTAssertFalse(r.add.isOpen)
    }

    func testNoConnectionOffersAnotherTry() async throws {
        final class Line: @unchecked Sendable { var up = false }
        let line = Line(), good = send()
        let r = try await rig(send: { if line.up { return try await good($0) }; throw URLError(.notConnectedToInternet) })
        await r.add.open("fake/cool")
        guard case .failed = r.add.stage else { return XCTFail() }
        XCTAssertFalse(r.add.limitReached)
        line.up = true
        await r.add.retry()
        XCTAssertEqual(try preview(r).info.fullName, "fake/cool")
    }

    func testAMissingProjectCannotBeAddedAnyway() async throws {
        let r = try await rig()
        await r.add.open("fake/nothing-here")
        XCTAssertFalse(r.add.canAddAnyway)
    }

    func testClosingTheWindowWhileItLooksKeepsItClosed() async throws {
        let r = try await rig(send: { _ in try await Task.sleep(for: .milliseconds(80)); return reply(200, #"{"full_name":"fake/slow","name":"slow","owner":{"login":"fake"}}"#) })
        let looking = Task { await r.add.open("fake/slow") }
        while !r.add.isOpen { await Task.yield() }
        r.add.close()
        await looking.value
        XCTAssertFalse(r.add.isOpen)
    }

    func testASelfHostedProjectIsFoundAndAdded() async throws {
        let r = try await rig(send: { q in
            XCTAssertNil(q.value(forHTTPHeaderField: "Authorization"), "the GitHub token stays with GitHub")
            switch q.url!.path {
            case "/api/v1/repos/team/tool": return reply(200, #"{"full_name":"team/tool","name":"tool","owner":{"login":"team"},"stars_count":2}"#)
            case "/api/v1/repos/team/tool/releases": return reply(200, #"[{"tag_name":"v3","assets":[{"name":"tool-macos.zip","browser_download_url":"https://git.example.test/tool-macos.zip"}]}]"#)
            default: return reply(404)
            }
        })
        await r.add.open("https://git.example.test/team/tool")
        XCTAssertEqual(try preview(r).chosen?.name, "tool-macos.zip")
        r.add.installNow = false; await r.add.add()
        XCTAssertEqual(r.library.apps.map(\.source), ["forgejo:git.example.test"])
    }

    func testNotesOnSavedProjects() async throws {
        let r = try await rig()
        var info = RepoInfo(); info.ownerLogin = "fake"; info.name = "cool"; info.fullName = "fake/cool"
        await r.add.toggleTryLater(info)
        await r.add.setNote("  from a friend ", for: r.library.tryLater[0])
        XCTAssertEqual(r.library.tryLater[0].note, "from a friend")
        await r.add.toggleTryLater(info)
        XCTAssertTrue(r.library.tryLater.isEmpty)
    }

    func testTheChosenFileIsRememberedAsAPatternThatSurvivesNewVersions() {
        let p = AddModel.assetPattern(for: "Tool-1.2.3-arm64.dmg")
        let rx = try! NSRegularExpression(pattern: p, options: .caseInsensitive)
        func hit(_ s: String) -> Bool { rx.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
        XCTAssertTrue(hit("Tool-1.2.3-arm64.dmg")); XCTAssertTrue(hit("Tool-2.0-arm64.dmg")); XCTAssertTrue(hit("Tool-10.11.12-arm64.dmg"))
        XCTAssertFalse(hit("Tool-2.0-x64.dmg")); XCTAssertFalse(hit("Tool-2.0-arm64.pkg")); XCTAssertFalse(hit("MyTool-2.0-arm64.dmg"))
    }

    func testImportingAListAddsEverythingAtOnceWithOneSave() async throws {
        let r = try await rig()
        await r.add.importList("https://github.com/fake/cool\nfake/other\nnot a link\nfake/cool", group: "Imported", installAfter: false)
        XCTAssertEqual(Set(r.library.apps.map(\.key)), ["github:fake/cool", "github:fake/other"])
        XCTAssertEqual(Set(r.library.apps.compactMap(\.group)), ["Imported"])
        XCTAssertTrue(r.library.customGroups.contains("Imported"))
        XCTAssertTrue(r.add.importStatus.hasPrefix("Imported 2 projects"), r.add.importStatus)
        await r.add.importList("fake/cool", group: "", installAfter: false)
        XCTAssertTrue(r.add.importStatus.contains("already in your library"), r.add.importStatus)
        await r.add.importList("   ", group: "", installAfter: false)
        XCTAssertTrue(r.add.importStatus.contains("Paste some"))
    }

    func testImportedLinksThatLeadNowhereAreNotKept() async throws {
        let r = try await rig()
        await r.add.importList("fake/cool\nfake/gone", group: "Browsers & Internet", installAfter: false)
        XCTAssertEqual(r.library.apps.map(\.key), ["github:fake/cool"]); XCTAssertTrue(r.add.importStatus.contains("1 couldn't be found"), r.add.importStatus)
        XCTAssertEqual(r.library.customGroups, [], "a type doesn't become one of the person's own groups")
    }
}
