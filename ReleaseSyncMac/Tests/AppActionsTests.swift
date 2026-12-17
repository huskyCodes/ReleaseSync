import ReleaseSyncKit
import XCTest
@testable import ReleaseSync

@MainActor
final class AppActionsTests: XCTestCase {
    private let repo = #"{"full_name":"fake/new-home","name":"new-home","owner":{"login":"fake"},"description":"Moved here","stargazers_count":5,"default_branch":"main"}"#

    private func send() -> HTTPSend {
        { [repo] r in
            let headers = ["x-ratelimit-remaining": "4000", "x-ratelimit-limit": "5000"]
            switch (r.url!.host!, r.url!.path) {
            case ("api.github.com", "/repos/fake/new-home"): return reply(200, repo, headers: headers)
            case ("api.github.com", "/repos/fake/new-home/releases"): return reply(200, #"[{"tag_name":"v3.0","published_at":"2026-02-01T00:00:00Z","assets":[{"name":"A-3.0.dmg","size":10,"browser_download_url":"https://e.test/A-3.0.dmg"}]}]"#, headers: headers)
            case ("api.github.com", "/repos/fake/tool"): return reply(200, #"{"full_name":"fake/tool","name":"tool","owner":{"login":"fake"},"default_branch":"main"}"#, headers: headers)
            case ("api.github.com", "/repos/fake/tool/releases"): return reply(200, #"[{"tag_name":"v2.0","published_at":"2026-01-01T00:00:00Z","assets":[{"name":"T-2.0.dmg","size":10,"browser_download_url":"https://e.test/T-2.0.dmg"}]}]"#, headers: headers)
            case ("api.github.com", "/repos/fake/tool/commits/main"): return reply(200, #"{"sha":"5397c0a1234567","commit":{"message":"Tidy","committer":{"date":"2026-03-01T00:00:00Z"}}}"#, headers: headers)
            case ("api.github.com", "/search/repositories"): return reply(200, "{\"items\":[\(repo)]}", headers: ["x-ratelimit-resource": "search"])
            case ("git.example.test", "/api/v1/repos/fake/self"): return reply(200, #"{"full_name":"fake/self","name":"self","owner":{"login":"fake"}}"#)
            default: return reply(404)
            }
        }
    }

    /// A library with one app, `fake/tool`, installed at 1.0 (or not), and nothing real behind it.
    private func rig(installed: String? = "v1.0", apps: [String] = ["tool"]) async -> AppModels {
        let b = AppModels.blank()
        let library = LibraryModel(secrets: InMemorySecrets(), store: temporaryStore(), client: SourceClient(token: "fake-token", send: send(), sleep: { _ in }))
        library.load()
        for name in apps { await library.edit { LibraryEdits.addApp(source: "github", owner: "fake", repo: name, in: &$0, now: $1) } }
        let records = installed.map { ["github:fake/tool": InstallRecord(key: "github:fake/tool", version: $0, bundlePath: "/nowhere/Tool.app", installedAt: .now(), assetName: "T-1.0.dmg")] } ?? [:]
        return AppModels(prefs: b.prefs, library: library, install: InstallModel(showing: records, log: b.activity, toasts: b.toasts), discover: b.discover, scan: b.scan, lan: b.lan, toasts: b.toasts, activity: b.activity)
    }
    private func tool(_ m: AppModels) -> SyncApp { m.library.apps.first { $0.repo == "tool" }! }
    private func until(_ what: () -> Bool, _ line: UInt = #line) async { for _ in 0..<300 where !what() { try? await Task.sleep(for: .milliseconds(10)) }; XCTAssertTrue(what(), line: line) }

    // MARK: groups

    func testMovingToGroups() async {
        let m = await rig()
        await m.actions.change { LibraryEdits.addGroup("Work", in: &$0, now: $1) }
        await m.actions.moveToGroup(tool(m), "Work")
        XCTAssertEqual(tool(m).group, "Work")
        await m.actions.moveToGroup(tool(m), "Browsers & Web")
        XCTAssertEqual(tool(m).group, "Browsers & Web"); XCTAssertEqual(m.library.customGroups, ["Work"], "a type doesn't become one of the person's own groups")
        await m.actions.moveToGroup(tool(m), LibraryLayout.displayGroup({ var a = tool(m); a.group = nil; return a }(), autoGroups: true))
        XCTAssertNil(tool(m).group, "its automatic group means no group of its own")
        XCTAssertFalse(m.actions.drop(["some text from another app"], on: "Work"), "only apps of the library can be dropped")
        XCTAssertTrue(m.actions.drop(["github:fake/tool"], on: "Work"))
        await until { tool(m).group == "Work" }
    }

    func testGroupQuestionsRefuseBlankAndTakenNames() async throws {
        let m = await rig()
        m.actions.askNewGroup(for: tool(m))
        let new = try XCTUnwrap(m.actions.prompt)
        XCTAssertEqual(new.onOK("  ", false), "Give the group a name."); XCTAssertEqual(new.onOK("other", false), "A group with that name already exists.", "types count too")
        XCTAssertNil(new.onOK(" Work ", false))
        await until { tool(m).group == "Work" }
        var heard = ""
        m.actions.askRenameGroup("Work") { heard = $0 }
        let rename = try XCTUnwrap(m.actions.prompt)
        XCTAssertEqual(rename.text, "Work"); XCTAssertNil(rename.onOK("Job", false))
        await until { heard == "Job" }
        XCTAssertEqual(tool(m).group, "Job")
        m.actions.askDeleteGroup("Job")
        let delete = try XCTUnwrap(m.actions.prompt)
        XCTAssertEqual(delete.message, "The 1 app inside goes back to its automatic group. Nothing is uninstalled.")
        XCTAssertNil(delete.onOK("", false))
        await until { m.library.customGroups.isEmpty && tool(m).group == nil }
    }

    // MARK: removing

    func testRemovingAsksUnlessTurnedOff() async throws {
        let m = await rig()
        m.nav.open(tool(m))
        m.actions.askRemove(tool(m))
        let question = try XCTUnwrap(m.actions.prompt)
        XCTAssertNil(question.check, "an app that isn't where it was can't be moved to the Trash"); XCTAssertEqual(m.library.apps.count, 1)
        m.actions.prompt = nil
        m.prefs.confirmRemove = false
        m.actions.askRemove(tool(m), always: true)
        XCTAssertNotNil(m.actions.prompt, "the Delete key always asks")
        m.actions.prompt = nil
        m.actions.askRemove(tool(m))
        XCTAssertNil(m.actions.prompt)
        await until { m.library.apps.isEmpty }
        XCTAssertNil(m.nav.drawerApp)
    }

    func testGoingBackToAnOlderVersionIsAskedFirst() async throws {
        let m = await rig(installed: "v2.0")
        await m.actions.check(tool(m))
        m.actions.askInstall(tool(m), tag: "v2.0", asset: nil)
        XCTAssertNil(m.actions.prompt, "the same version again isn't going back")
        m.actions.askInstall(tool(m), tag: "v1.0", asset: nil)
        XCTAssertEqual(m.actions.prompt?.title, "Go back to v1.0?"); XCTAssertEqual(m.actions.prompt?.ok, "Install the older version")
    }

    func testAnAppThatLeavesTheLibraryIsNotRememberedAsInstalled() async {
        let m = await rig()
        m.prefs.confirmRemove = false
        m.actions.askRemove(tool(m))
        await until { m.library.apps.isEmpty && m.install.records.isEmpty }
        XCTAssertTrue(m.library.apps.isEmpty); XCTAssertTrue(m.install.records.isEmpty, "or it couldn't be added again")
    }

    func testUninstallIsHonestWhenTheAppIsGone() async throws {
        let m = await rig()
        m.actions.askUninstall(tool(m))
        XCTAssertEqual(m.actions.prompt?.title, "Mark tool as uninstalled?")
        let none = await rig(installed: nil)
        none.actions.askUninstall(tool(none))
        XCTAssertNil(none.actions.prompt)
        m.actions.prompt = nil; m.prefs.confirmRemove = false
        m.actions.askUninstall(tool(m))
        XCTAssertNotNil(m.actions.prompt, "this is always asked")
    }

    // MARK: versions

    func testSkippingAndHiding() async {
        let m = await rig()
        await m.actions.check(tool(m))
        XCTAssertTrue(m.actions.facts(tool(m)).hasUpdate); XCTAssertEqual(m.toasts.items.last?.message, "tool has an update: v2.0"); XCTAssertEqual(m.actions.updatable.count, 1)
        await m.actions.toggleSkip(tool(m))
        XCTAssertEqual(tool(m).skippedVersion, "v2.0"); XCTAssertEqual(m.actions.updatable.count, 0)
        await m.actions.toggleSkip(tool(m))
        XCTAssertNil(tool(m).skippedVersion)
        m.nav.open(tool(m))
        await m.actions.toggleHidden(tool(m))
        XCTAssertTrue(tool(m).hidden); XCTAssertNil(m.nav.drawerApp)
        XCTAssertTrue(m.actions.lastCheckText.hasPrefix("Last checked "))
    }

    func testReinstallOffersTheInstalledVersionOrElseTheLatest() async throws {
        let same = await rig(installed: "v2.0")
        await same.actions.check(tool(same))
        same.actions.askReinstall(tool(same))
        XCTAssertEqual(same.actions.prompt?.message, "ReleaseSync will install version 2.0 over the current copy. Its settings and data are left alone.")
        let unknown = await rig(installed: "v1.0")
        XCTAssertFalse(unknown.actions.canReinstall(tool(unknown)), "nothing is known to download yet")
        await unknown.actions.check(tool(unknown))
        unknown.actions.askReinstall(tool(unknown))
        XCTAssertTrue(try XCTUnwrap(unknown.actions.prompt).message.contains("version 2.0"))
    }

    func testFollowingSourceCodeAndBack() async {
        let m = await rig(installed: nil)
        await m.actions.toggleSource(tool(m))
        XCTAssertTrue(tool(m).trackSource); XCTAssertEqual(m.library.releases["github:fake/tool"]?.latestTag, "main@5397c0a")
        XCTAssertEqual(m.actions.facts(tool(m)).latestLabel, "Latest commit")
        await m.actions.toggleSource(tool(m))
        XCTAssertFalse(tool(m).trackSource); XCTAssertEqual(m.library.releases["github:fake/tool"]?.latestTag, "v2.0")
    }

    func testTheInstallFolderForSourceCodeIsItsOwn() async throws {
        let m = await rig(installed: nil), full = FileManager.default.temporaryDirectory.appendingPathComponent("RSFull-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: full, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: full.appendingPathComponent("holiday.txt"))
        defer { try? FileManager.default.removeItem(at: full) }
        m.actions.chooseFolder = { _, _ in full }
        await m.actions.chooseInstallFolder(tool(m))
        XCTAssertTrue(m.toasts.items.last!.message.contains(full.lastPathComponent + " the next"))
        await m.actions.change { LibraryEdits.setTrackSource("github:fake/tool", true, in: &$0, now: $1) }
        await m.actions.chooseInstallFolder(tool(m))
        XCTAssertTrue(m.toasts.items.last!.message.contains(full.lastPathComponent + "/tool the next"), m.toasts.items.last!.message)
        m.actions.resetInstallFolder(tool(m))
    }

    // MARK: another repository

    func testChangingTheRepositoryKeepsTheAppAndLooksAgain() async throws {
        let m = await rig(installed: nil)
        await m.actions.change { LibraryEdits.setNote("github:fake/tool", "mine", in: &$0, now: $1) }
        m.nav.open(tool(m))
        m.actions.changeRepository(tool(m))
        let window = try XCTUnwrap(m.actions.relinking)
        window.text = "ftp://nowhere"
        await window.submit()
        XCTAssertEqual(window.problem, "That doesn't look like a repository address.")
        window.text = "https://github.com/fake/new-home"
        await window.submit()
        guard case .found(let repo) = window.stage else { return XCTFail("\(window.stage)") }
        XCTAssertEqual(repo.description, "Moved here"); XCTAssertEqual(m.library.apps.map(\.repo), ["tool"], "nothing changes until the person says so")
        await window.confirm()
        XCTAssertNil(m.actions.relinking); XCTAssertEqual(m.library.apps.map(\.key), ["github:fake/new-home"]); XCTAssertEqual(m.library.apps[0].note, "mine")
        XCTAssertEqual(m.nav.drawerApp?.key, "github:fake/new-home"); XCTAssertEqual(m.library.releases["github:fake/new-home"]?.latestTag, "v3.0")
    }

    func testAProjectThatIsAlreadyInTheLibraryIsRefused() async throws {
        let m = await rig(apps: ["tool", "new-home"])
        m.actions.changeRepository(tool(m))
        let window = try XCTUnwrap(m.actions.relinking)
        window.text = "new home"
        await window.submit()
        guard case .results(let found) = window.stage else { return XCTFail("\(window.stage)") }
        window.choose(found[0])
        await window.confirm()
        XCTAssertEqual(window.problem, "fake/new-home is already in your library as another entry."); XCTAssertEqual(m.library.apps.count, 2)
        window.text = "https://git.example.test/fake/self"
        await window.submit()
        guard case .found(let own) = window.stage else { return XCTFail("\(window.problem ?? "")") }
        XCTAssertEqual(own.source, "forgejo:git.example.test", "a self-hosted site is worked out")
    }

    func testLinksAreOnlyEverHttps() async {
        let m = await rig()
        await m.actions.check(tool(m))
        XCTAssertEqual(m.actions.releasesPage(tool(m))?.absoluteString, "https://github.com/fake/tool/releases")
    }
}

final class ReleasePickTests: XCTestCase {
    private func release(_ tag: String, day: Int64, files: [String]) -> ReleaseSummary {
        var r = ReleaseSummary(); r.tag = tag; r.published = Timestamp(ticks: day * Timestamp.days(1)); r.notes = "Notes of \(tag)"; r.assets = files.map { AssetInfo(name: $0, url: "https://e.test/" + $0, size: 1_048_576) }
        return r
    }
    private func facts(installed: String?, source: Bool = false) -> ReleaseFacts {
        var app = SyncApp(); app.owner = "fake"; app.repo = "tool"; app.trackSource = source
        var info = AppRelease()
        info.releases = [release("v3", day: 30, files: ["T-3.dmg", "T-3-portable.zip", "T-3-setup.exe"]), release("v2", day: 20, files: ["T-2.dmg"]), release("v1", day: 10, files: ["T-1.exe"])]
        info.latestTag = "v3"; info.latestPublished = info.releases[0].published; info.assets = info.releases[0].assets; info.latestNotes = "Notes of v3"
        return ReleaseFacts(app, info, installed: installed)
    }

    func testTheLatestVersionAndBestFileAreChosenFirst() {
        let p = ReleasePick(facts: facts(installed: nil))
        XCTAssertEqual(p.selected?.tag, "v3"); XCTAssertEqual(p.files.count, 2, "only what could install on a Mac"); XCTAssertEqual(p.file?.name, "T-3.dmg")
        XCTAssertNil(p.pickedFile); XCTAssertEqual(p.installText, "Install this version"); XCTAssertTrue(p.label(p.selected!).contains("latest"))
        XCTAssertEqual(ReleasePick(facts: facts(installed: nil), fileName: "T-3-portable.zip").file?.name, "T-3-portable.zip")
    }

    func testTheButtonSaysWhatWillHappen() {
        XCTAssertEqual(ReleasePick(facts: facts(installed: "v2"), tag: "v2").installText, "Reinstall this version")
        XCTAssertEqual(ReleasePick(facts: facts(installed: "v3"), tag: "v2").installText, "Roll back to this version")
        XCTAssertEqual(ReleasePick(facts: facts(installed: "v2"), tag: "v3").installText, "Install this version")
        XCTAssertEqual(ReleasePick(facts: facts(installed: "v1", source: true), tag: "v3").installText, "Download this source")
    }

    func testAVersionWithoutAMacFileSaysSo() {
        let p = ReleasePick(facts: facts(installed: nil), tag: "v1")
        XCTAssertNil(p.file); XCTAssertEqual(p.fileText, "No Mac file found in this release.")
    }

    func testNotesCoverEveryVersionMissed() {
        let behind = facts(installed: "v1")
        XCTAssertEqual(behind.notesHeader, "WHAT'S NEW SINCE YOUR VERSION"); XCTAssertTrue(behind.notesText.contains("Notes of v3")); XCTAssertTrue(behind.notesText.contains("Notes of v2")); XCTAssertFalse(behind.notesText.contains("Notes of v1"))
        XCTAssertEqual(facts(installed: "v2").notesHeader, "WHAT'S NEW"); XCTAssertEqual(facts(installed: "v2").notesText, "Notes of v3")
    }
}
