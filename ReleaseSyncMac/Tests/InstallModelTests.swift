import ReleaseSyncKit
import XCTest
@testable import ReleaseSync

final class InstallFactsTests: XCTestCase {
    func app(_ tweak: (inout SyncApp) -> Void = { _ in }) -> SyncApp { var a = SyncApp(); a.owner = "fake"; a.repo = "tool"; a.key = "github:fake/tool"; tweak(&a); return a }
    func info(latest: String = "v2.0", tags: [String] = ["v2.0", "v1.5", "v1.0"], mac: Bool = true) -> AppRelease {
        var i = AppRelease(); i.latestTag = latest; i.lastChecked = Timestamp.now(); i.latestPublished = Timestamp.now()
        i.assets = [AssetInfo(name: mac ? "Tool-universal.dmg" : "Tool-setup.exe", url: "https://e.test/x")]
        i.releases = tags.enumerated().map { n, t in var s = ReleaseSummary(); s.tag = t; s.published = Timestamp.now() - Timestamp.days(Int64(n) * 30); s.assets = i.assets; return s }
        return i
    }

    func testNotInstalledOffersInstall() {
        let f = ReleaseFacts(app(), info(), installed: nil)
        XCTAssertEqual(f.actionText, "Install"); XCTAssertEqual(f.statusText, "Not installed"); XCTAssertFalse(f.hasUpdate)
    }

    func testAnOlderInstalledVersionOffersAnUpdate() {
        let f = ReleaseFacts(app(), info(), installed: "v1.5")
        XCTAssertTrue(f.hasUpdate); XCTAssertEqual(f.actionText, "Update"); XCTAssertEqual(f.statusText, "Update available"); XCTAssertEqual(f.versionText, "v1.5  →  v2.0")
    }

    func testTheLatestVersionIsUpToDateAndHasNoButton() {
        let f = ReleaseFacts(app(), info(), installed: "v2.0")
        XCTAssertFalse(f.hasUpdate); XCTAssertNil(f.actionText); XCTAssertEqual(f.statusText, "Up to date"); XCTAssertEqual(f.versionText, "v2.0")
    }

    func testIgnoredOrSkippedUpdatesAreNotOffered() {
        let ignored = ReleaseFacts(app { $0.ignoreUpdates = true }, info(), installed: "v1.5")
        XCTAssertFalse(ignored.hasUpdate); XCTAssertTrue(ignored.updateIgnored); XCTAssertEqual(ignored.statusText, "Update ignored"); XCTAssertNil(ignored.actionText)
        let skipped = ReleaseFacts(app { $0.skippedVersion = "v2.0" }, info(), installed: "v1.5")
        XCTAssertFalse(skipped.hasUpdate); XCTAssertEqual(skipped.statusText, "Skipped v2.0")
    }

    func testWhileWorkingTheStatusSaysSoAndThereIsNoButton() {
        let f = ReleaseFacts(app(), info(), installed: "v1.5", busy: "Downloading")
        XCTAssertEqual(f.statusText, "Working…"); XCTAssertNil(f.actionText)
    }

    func testAnAppThatUpdatedItselfPastWhatIsKnownIsNoticed() {
        XCTAssertTrue(ReleaseFacts(app(), info(tags: ["v2.0", "v1.5"]), installed: "v1.9").versionUnrecognized)
        XCTAssertFalse(ReleaseFacts(app(), info(tags: ["v2.0", "v1.5"]), installed: "v1.5").versionUnrecognized)
        XCTAssertFalse(ReleaseFacts(app(), info(), installed: "v2.0").versionUnrecognized)
        XCTAssertFalse(ReleaseFacts(app(), info(), installed: nil).versionUnrecognized)
    }

    func testAnUnknownInstalledTagIsTreatedAsOlderThanTheKnownReleases() {
        // an app that updated itself leaves a version that isn't a release: it must not look newer than the latest, nor like a rollback
        let f = ReleaseFacts(app(), info(), installed: "9.9.9-custom")
        XCTAssertNotNil(f.publishedOf("9.9.9-custom"))
        XCTAssertLessThan(f.publishedOf("9.9.9-custom")!, f.publishedOf("v1.0")!)
    }

    func testNoMacFileMeansNoButtonAndAReason() {
        let f = ReleaseFacts(app(), info(mac: false), installed: nil)
        XCTAssertNil(f.actionText)
        XCTAssertTrue(f.noInstallableFileText?.contains("Tool-setup.exe") == true)
        XCTAssertNil(ReleaseFacts(app(), info(), installed: nil).noInstallableFileText)
    }

    func testSourceCodeHasItsOwnWords() {
        var i = AppRelease(); i.latestTag = "main@2222222"; i.lastChecked = .now(); i.latestPublished = .now(); i.assets = [AssetInfo(name: "tool-main.zip", url: "https://e.test/x")]
        let source = app { $0.trackSource = true }, new = ReleaseFacts(source, i), old = ReleaseFacts(source, i, installed: "main@1111111", sourceFolder: "~/Code/tool"), now = ReleaseFacts(source, i, installed: "main@2222222")
        XCTAssertEqual(new.actionText, "Download source"); XCTAssertEqual(old.actionText, "Update source"); XCTAssertEqual(old.statusText, "New source code"); XCTAssertEqual(now.statusText, "Latest source"); XCTAssertNil(now.actionText)
        XCTAssertEqual(new.macAsset?.name, "tool-main.zip"); XCTAssertEqual(new.hasMacBuild, true); XCTAssertFalse(old.versionUnrecognized); XCTAssertEqual(new.launchText, "Open folder"); XCTAssertEqual(new.reinstallText, "Download source again")
        XCTAssertEqual([new.latestLabel, new.releasedLabel, new.releasePageText], ["Latest commit", "Committed", "View this commit"]); XCTAssertTrue(new.publishedLine?.hasPrefix("Committed ") == true)
        XCTAssertTrue(old.sourceNoteText.contains("on its main branch")); XCTAssertTrue(old.sourceNoteText.contains("~/Code/tool"))
        // a branch called after a version isn't a version: going back and forth can't look like an older release
        var dotted = i; dotted.latestTag = "release-1.2@1111111"; XCTAssertTrue(ReleaseFacts(source, dotted, installed: "release-1.2@9999999").hasUpdate)
    }

    func testAMissingProjectAndOneWithoutReleases() {
        var i = AppRelease(); i.lastChecked = .now(); i.lastError = "It isn't there any more."; i.repoMissing = true
        XCTAssertEqual(ReleaseFacts(app(), i).statusText, "Project not found"); XCTAssertEqual(ReleaseFacts(app(), i, installed: "v1").statusText, "Project not found")
        i.repoMissing = nil; i.lastError = "No releases have been published for this repository."
        XCTAssertTrue(ReleaseFacts(app(), i).canFollowSource); XCTAssertFalse(ReleaseFacts(app { $0.trackSource = true }, i).canFollowSource)
    }

    func testNotesCoverEveryVersionSinceYours() {
        var i = info(tags: ["v2.0", "v1.5-beta", "v1.5", "v1.0"]); i.latestNotes = "latest"
        for n in i.releases.indices { i.releases[n].notes = "notes " + i.releases[n].tag }
        i.releases[1].prerelease = true; i.releases[2].notes = nil
        let behind = ReleaseFacts(app(), i, installed: "v1.0")
        XCTAssertEqual(behind.notesHeader, "WHAT'S NEW SINCE YOUR VERSION"); XCTAssertTrue(behind.notesText.contains("notes v2.0")); XCTAssertTrue(behind.notesText.contains("No release notes were provided.")); XCTAssertFalse(behind.notesText.contains("beta"))
        let one = ReleaseFacts(app(), i, installed: "v1.5"); XCTAssertEqual(one.notesHeader, "WHAT'S NEW"); XCTAssertEqual(one.notesText, "latest")
    }

    func testDifferentTagStylesAreComparedByTheirDates() {
        var i = info(latest: "nx2-build-90", tags: ["nx2-build-90", "build-83"], mac: true)
        i.releases[0].published = Timestamp.now(); i.releases[1].published = Timestamp.now() - Timestamp.days(30)
        XCTAssertTrue(ReleaseFacts(app(), i, installed: "build-83").hasUpdate)
        i.releases[0].published = Timestamp.now() - Timestamp.days(60)
        XCTAssertFalse(ReleaseFacts(app(), i, installed: "build-83").hasUpdate)
    }
}

@MainActor
final class InstallModelTests: XCTestCase {
    var root: URL!
    var fm: FileManager { .default }
    override func setUp() { root = fm.temporaryDirectory.appendingPathComponent("RSModel-" + UUID().uuidString, isDirectory: true); try? fm.createDirectory(at: root, withIntermediateDirectories: true) }
    override func tearDown() { try? fm.removeItem(at: root) }

    func zipOfApp(version: String) async throws -> URL {
        let src = root.appendingPathComponent("src-\(version)", isDirectory: true)
        let app = src.appendingPathComponent("Tool.app", isDirectory: true)
        try fm.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try (["CFBundleIdentifier": "test.releasesync.model", "CFBundleShortVersionString": version, "CFBundleExecutable": "t"] as NSDictionary).write(to: app.appendingPathComponent("Contents/Info.plist"))
        try "#!/bin/sh\n".write(to: app.appendingPathComponent("Contents/MacOS/t"), atomically: true, encoding: .utf8)
        let z = root.appendingPathComponent("Tool-\(version)-mac.zip")
        _ = try await ProcessRunner().run("/usr/bin/ditto", ["-c", "-k", "--keepParent", app.path, z.path], timeout: 60)
        return z
    }

    let toasts = Toasts()
    func make(pause: Duration = .zero) -> (InstallModel, ActivityLog) {
        let log = ActivityLog()
        let applications = root.appendingPathComponent("Applications", isDirectory: true)
        try? fm.createDirectory(at: applications, withIntermediateDirectories: true)
        let installer = MacInstaller(paths: InstallPaths(applications: applications, backups: root.appendingPathComponent("Backups"), downloads: root.appendingPathComponent("Downloads")),
                                     store: InstallStore(url: root.appendingPathComponent("installs.json")), downloader: LocalDownloader(pause: pause))
        let downloads = root.appendingPathComponent("Saved", isDirectory: true)
        installer.settings = { InstallerSettings(downloadsFolder: downloads, markDownloaded: false) }
        installer.processes = FakeProcesses()
        installer.trash = { try FileManager.default.removeItem(at: $0) }
        return (InstallModel(installer: installer, log: log, toasts: toasts), log)
    }

    func app(trust: Bool) -> SyncApp { var a = SyncApp(); a.owner = "fake"; a.repo = "tool"; a.key = "github:fake/tool"; a.trustUnsigned = trust; return a }
    func info(_ zip: URL, tag: String) -> AppRelease {
        var i = AppRelease(); i.latestTag = tag; i.lastChecked = Timestamp.now()
        i.assets = [AssetInfo(name: zip.lastPathComponent, url: zip.absoluteString, size: 10)]
        var r = ReleaseSummary(); r.tag = tag; r.assets = i.assets; i.releases = [r]
        return i
    }

    func testInstallingRecordsTheVersionAndTheActivityLogSaysSo() async throws {
        let (m, log) = make()
        let z = try await zipOfApp(version: "1.0")
        await m.install(app(trust: true), info: info(z, tag: "v1.0"))
        XCTAssertEqual(m.installedVersion(for: "github:fake/tool"), "v1.0")
        XCTAssertNil(m.progress(for: "github:fake/tool"), "done")
        XCTAssertTrue(log.entries.contains { $0.text.contains("is now at v1.0") })
        let f = m.facts(app(trust: true), info(z, tag: "v1.0"))
        XCTAssertEqual(f.statusText, "Up to date")
    }

    func testAnUnsignedAppWaitsForTheAnswer() async throws {
        let (m, _) = make()
        let z = try await zipOfApp(version: "1.0")
        let task = Task { await m.install(self.app(trust: false), info: self.info(z, tag: "v1.0")) }
        for _ in 0..<200 where m.question == nil { try await Task.sleep(for: .milliseconds(20)) }
        let q = try XCTUnwrap(m.question)
        if case .findings(let findings, canTrust: true) = q.kind { XCTAssertTrue(findings.joined().contains("isn't signed")) } else { XCTFail() }
        XCTAssertNil(m.installedVersion(for: "github:fake/tool"), "nothing is installed while the question is open")
        m.answer(.no, to: q.id)
        await task.value
        XCTAssertNil(m.installedVersion(for: "github:fake/tool"))
        XCTAssertNil(m.question)

        let again = Task { await m.install(self.app(trust: false), info: self.info(z, tag: "v1.0")) }
        for _ in 0..<200 where m.question == nil { try await Task.sleep(for: .milliseconds(20)) }
        m.answer(.yes, to: try XCTUnwrap(m.question).id)
        await again.value
        XCTAssertEqual(m.installedVersion(for: "github:fake/tool"), "v1.0")
    }

    func testAnAppWithNoMacFileSaysSoInsteadOfDoingAnything() async throws {
        let (m, log) = make()
        var i = AppRelease(); i.latestTag = "v1"; i.assets = [AssetInfo(name: "Tool-setup.exe", url: "https://e.test/x")]
        await m.install(app(trust: true), info: i)
        XCTAssertNil(m.installedVersion(for: "github:fake/tool"))
        XCTAssertTrue(log.entries.last?.text.contains("no download for the Mac") == true)
    }

    func testAnAppRemovedOutsideReleaseSyncIsForgottenAndOneThatUpdatedItselfIsNoticed() async throws {
        let (m, log) = make()
        let z = try await zipOfApp(version: "1.0")
        await m.install(app(trust: true), info: info(z, tag: "v1.0"))
        let path = try XCTUnwrap(m.records["github:fake/tool"]?.bundlePath)
        // the app updates itself to 1.5
        try (["CFBundleIdentifier": "test.releasesync.model", "CFBundleShortVersionString": "1.5", "CFBundleExecutable": "t"] as NSDictionary).write(to: URL(fileURLWithPath: path).appendingPathComponent("Contents/Info.plist"))
        var known = AppRelease(); var r1 = ReleaseSummary(); r1.tag = "v1.5"; var r0 = ReleaseSummary(); r0.tag = "v1.0"; known.releases = [r1, r0]
        await m.reconcile(releases: ["github:fake/tool": known])
        XCTAssertEqual(m.installedVersion(for: "github:fake/tool"), "v1.5", "matched to the release it is")
        XCTAssertTrue(log.entries.contains { $0.text.contains("updated outside ReleaseSync") })
        try fm.removeItem(atPath: path)
        await m.reconcile(releases: [:])
        XCTAssertNil(m.installedVersion(for: "github:fake/tool"))
    }

    func testUpdateAllOnlyTouchesAppsWithUpdates() async throws {
        let (m, _) = make()
        let z1 = try await zipOfApp(version: "1.0"), z2 = try await zipOfApp(version: "2.0")
        await m.install(app(trust: true), info: info(z1, tag: "v1.0"))
        var latest = info(z2, tag: "v2.0"); var old = ReleaseSummary(); old.tag = "v1.0"; old.assets = info(z1, tag: "v1.0").assets; latest.releases.append(old)
        await m.updateAll([(app(trust: true), latest)])
        XCTAssertEqual(m.installedVersion(for: "github:fake/tool"), "v2.0")
    }

    // MARK: one thing at a time

    private func other(_ name: String, trust: Bool = true) -> SyncApp { var a = app(trust: trust); a.repo = name; a.key = "github:fake/" + name; return a }
    private func until(_ what: () -> Bool, _ line: UInt = #line) async { for _ in 0..<500 where !what() { try? await Task.sleep(for: .milliseconds(20)) }; XCTAssertTrue(what(), line: line) }
    /// Puts apps with their own names into one zip each, so they don't take each other's place.
    private func zipOfApp(named name: String, version: String = "1.0") async throws -> URL {
        let z = try await zipOfApp(version: version), src = root.appendingPathComponent("named-" + name, isDirectory: true); try fm.createDirectory(at: src, withIntermediateDirectories: true)
        let to = src.appendingPathComponent(name + ".app"); try? fm.removeItem(at: to); try fm.copyItem(at: root.appendingPathComponent("src-\(version)/Tool.app"), to: to); try fm.removeItem(at: z)
        let out = root.appendingPathComponent(name + "-mac.zip"); try? fm.removeItem(at: out)
        _ = try await ProcessRunner().run("/usr/bin/ditto", ["-c", "-k", "--keepParent", to.path, out.path], timeout: 60)
        return out
    }

    func testCancelStopsADownloadAndAnAppIsOnlyInstalledOnceAtATime() async throws {
        let (m, log) = make(pause: .seconds(30)), i = info(try await zipOfApp(version: "1.0"), tag: "v1.0"), a = app(trust: true)
        let task = Task { await m.install(a, info: i) }
        await until { m.progress(for: a.key)?.text.hasPrefix("Downloading") == true }
        await m.install(a, info: i); XCTAssertNotNil(m.progress(for: a.key), "the second one did nothing")
        m.cancel(a); await task.value
        XCTAssertNil(m.progress(for: a.key)); XCTAssertNil(m.records[a.key]); XCTAssertEqual(log.entries.last?.text, "Cancelled tool")
        XCTAssertEqual(log.entries.filter { $0.text.hasPrefix("Installing") }.count, 1)
    }

    func testTwoQuestionsWaitTheirTurnAndCancellingAnswersItsOwn() async throws {
        let (m, _) = make(), a = other("one", trust: false), b = other("two", trust: false), c = other("three", trust: false)
        let ia = info(try await zipOfApp(named: "one"), tag: "v1"), ib = info(try await zipOfApp(named: "two"), tag: "v1"), ic = info(try await zipOfApp(named: "three"), tag: "v1")
        var trusted: [String] = []; m.trustUnsigned = { trusted.append($0) }
        let ta = Task { await m.install(a, info: ia) }; await until { m.question?.key == a.key }
        let tb = Task { await m.install(b, info: ib) }, tc = Task { await m.install(c, info: ic) }
        try await Task.sleep(for: .seconds(1)); XCTAssertEqual(m.question?.key, a.key, "nobody's answer is taken away")
        let first = try XCTUnwrap(m.question); m.cancel(c); await tc.value; XCTAssertNil(m.records[c.key])
        m.answer(.yesAndMore, to: first.id); m.answer(.yes, to: first.id); XCTAssertNil(m.question, "the first window closes before the next one opens")
        await ta.value; XCTAssertNotNil(m.records[a.key]); XCTAssertEqual(trusted, [a.key])
        await until { m.question?.key == b.key }
        m.cancel(b); await tb.value
        XCTAssertNil(m.records[b.key]); XCTAssertNil(m.question)
    }

    func testUpdatingEverythingSaysHowItWentOnce() async throws {
        let (m, log) = make(); var items: [(app: SyncApp, info: AppRelease?)] = []
        for n in ["a", "b", "c", "d"] {
            let app = other(n), old = info(try await zipOfApp(named: n), tag: "v1.0"); await m.install(app, info: old)
            var new = info(try await zipOfApp(named: n, version: "2.0"), tag: "v2.0"); new.releases += old.releases
            if n == "d" { new.assets[0].digest = "sha256:" + String(repeating: "0", count: 64); new.releases[0].assets = new.assets }
            items.append((app, new))
        }
        let before = toasts.items.count, summary = await m.updateAll(items)
        XCTAssertEqual(summary.updated.sorted(), ["a", "b", "c"]); XCTAssertEqual(summary.problems.keys.sorted(), ["d"]); XCTAssertEqual(toasts.items.count, before, "whoever asked says it, in one message")
        XCTAssertTrue(summary.text?.hasPrefix("Updated 3 apps. d couldn't be updated: The download's checksum") == true, summary.text ?? ""); XCTAssertEqual(m.installedVersion(for: "github:fake/d"), "v1.0")
        XCTAssertTrue(log.entries.contains { $0.text.hasPrefix("d: ") && $0.kind == .error })
        XCTAssertEqual(InstallModel.UpdateSummary(updated: ["X"]).text, "Updated X."); XCTAssertNil(InstallModel.UpdateSummary().text)
        XCTAssertEqual(InstallModel.UpdateSummary(updated: ["X", "Y"], problems: ["B": "no", "A": "no"]).text, "Updated 2 apps. 2 couldn't be updated: A, B. Activity says why.")
    }

    // MARK: versions

    func testGoingBackReinstallingAndRestoring() async throws {
        let (m, log) = make(), a = app(trust: true), z1 = try await zipOfApp(version: "1.0"), z2 = try await zipOfApp(version: "2.0")
        var i = info(z2, tag: "v2.0"); i.releases.append(info(z1, tag: "v1.0").releases[0])
        await m.install(a, info: i); await m.install(a, info: i, tag: "v1.0")
        XCTAssertEqual(m.installedVersion(for: a.key), "v1.0"); XCTAssertTrue(log.entries.contains { $0.text.hasPrefix("Rolling back") }); XCTAssertTrue(toasts.items.contains { $0.message.contains("rolled back to v1.0") })
        XCTAssertEqual(m.backups(for: a), [], "looked up in the background"); await until { m.backups(for: a).count == 1 }
        let kept = m.backups(for: a)[0]; XCTAssertEqual(kept.version, "v2.0")
        await m.restore(kept, of: a); XCTAssertEqual(m.installedVersion(for: a.key), "v2.0")
        var alone = i; alone.releases.removeFirst()      // the latest version isn't in the list
        await m.reinstall(a, info: alone); XCTAssertEqual(m.installedVersion(for: a.key), "v2.0"); XCTAssertTrue(log.entries.last?.text.contains("is now at v2.0") == true)
        await m.install(a, info: i, tag: "v2.0", asset: i.assets[0]); XCTAssertEqual(m.records[a.key]?.assetName, i.assets[0].name)
    }

    func testDownloadOnlyShowsTheFileAndInstallsNothing() async throws {
        let (m, _) = make(), z = try await zipOfApp(version: "1.0"); var shown: [URL] = []; m.showInFinder = { shown = $0 }
        await m.downloadOnly(app(trust: true), tag: "v1.0", asset: info(z, tag: "v1.0").assets[0])
        XCTAssertEqual(shown.map(\.lastPathComponent), [z.lastPathComponent]); XCTAssertTrue(fm.fileExists(atPath: shown[0].path)); XCTAssertTrue(m.records.isEmpty)
    }

    // MARK: where an app is

    func testMarkingLocatingForgettingAndOpening() async throws {
        let (m, _) = make(), a = app(trust: true); var opened: [URL] = []; m.openItem = { opened.append($0) }
        await m.markInstalled(a, version: "v1.0")
        XCTAssertEqual(m.installedVersion(for: a.key), "v1.0"); XCTAssertFalse(m.canOpen(a)); await m.reconcile(releases: [:]); XCTAssertNotNil(m.records[a.key], "it never had a place, so it can't have gone")
        _ = try await zipOfApp(version: "1.5"); let here = root.appendingPathComponent("src-1.5/Tool.app")
        await m.locate(a, at: root, info: nil); XCTAssertEqual(toasts.items.last?.kind, .warn); XCTAssertFalse(m.canOpen(a))
        var i = AppRelease(); var r = ReleaseSummary(); r.tag = "v1.5"; i.releases = [r]
        await m.locate(a, at: here, info: i)
        XCTAssertEqual(m.installedVersion(for: a.key), "v1.5"); XCTAssertTrue(m.canOpen(a)); m.open(a); XCTAssertEqual(opened.map(\.lastPathComponent), ["Tool.app"])
        await m.locate(other("second"), at: here, info: i); XCTAssertNil(m.records["github:fake/second"], "one app belongs to one project")
        await m.markInstalled(a, version: "v1.6"); XCTAssertTrue(m.canOpen(a), "its place stays known")
        await m.reconcile(releases: [:]); XCTAssertEqual(m.installedVersion(for: a.key), "v1.6", "what the person said isn't taken for an update")
        await m.forgetInstall(a); XCTAssertNil(m.records[a.key]); XCTAssertTrue(fm.fileExists(atPath: here.path))
        let saved = await m.installer.store.all(); XCTAssertTrue(saved.isEmpty)
    }

    func testAChosenFolderIsUsedRememberedAndFollowsTheProject() async throws {
        let (m, _) = make(), a = app(trust: true), mine = root.appendingPathComponent("Mine", isDirectory: true), next = root.appendingPathComponent("Next", isDirectory: true); try fm.createDirectory(at: next, withIntermediateDirectories: true)
        m.setCustomFolder(mine, for: a.key); await m.install(a, info: info(try await zipOfApp(version: "1.0"), tag: "v1.0"))
        XCTAssertTrue(m.records[a.key]!.bundlePath.contains("/Mine/")); await m.move(a, to: next); XCTAssertTrue(m.records[a.key]!.bundlePath.contains("/Next/"))
        await m.rekey(from: a.key, to: "github:fake/new"); XCTAssertNil(m.records[a.key]); XCTAssertEqual(m.records["github:fake/new"]?.version, "v1.0"); XCTAssertEqual(m.customFolder(for: "github:fake/new")?.lastPathComponent, "Next")
        for _ in 0..<100 where await m.installer.store.folders()["github:fake/new"] == nil { try await Task.sleep(for: .milliseconds(20)) }
        let (again, _) = make(); await again.load()
        XCTAssertEqual(again.records["github:fake/new"]?.version, "v1.0"); XCTAssertEqual(again.customFolder(for: "github:fake/new")?.lastPathComponent, "Next"); XCTAssertNil(again.customFolder(for: a.key))
        var n = a; n.key = "github:fake/new"; await again.uninstall(n); XCTAssertNil(again.records[n.key]); XCTAssertFalse(fm.fileExists(atPath: next.appendingPathComponent("Tool.app").path))
    }

    func testAnAppOnADiskThatIsntConnectedIsStillInstalled() async throws {
        let (m, _) = make()
        try await m.installer.store.set(InstallRecord(key: "github:fake/away", version: "v1", bundlePath: "/Volumes/RS-no-such-disk/A.app", installedAt: .now(), assetName: "x"))
        await m.load(); XCTAssertNotNil(m.records["github:fake/away"])
    }

    func testSourceCodeOpensItsFolder() async throws {
        let (m, _) = make(); var a = app(trust: false); a.trackSource = true; var opened: [URL] = [], shown: [URL] = []; m.openItem = { opened.append($0) }; m.showInFinder = { shown = $0 }
        let code = root.appendingPathComponent("tool-main", isDirectory: true); try fm.createDirectory(at: code, withIntermediateDirectories: true); try "x".write(to: code.appendingPathComponent("readme"), atomically: true, encoding: .utf8)
        let z = root.appendingPathComponent("tool-main.zip"); _ = try await ProcessRunner().run("/usr/bin/ditto", ["-c", "-k", "--keepParent", code.path, z.path], timeout: 60)
        await m.install(a, info: info(z, tag: "main@1234567"))
        XCTAssertEqual(m.installedVersion(for: a.key), "main@1234567"); m.open(a); XCTAssertEqual(opened.map(\.lastPathComponent), ["tool"]); XCTAssertEqual(shown, [])
        await m.uninstall(a); XCTAssertNil(m.records[a.key]); XCTAssertFalse(fm.fileExists(atPath: opened[0].path))
    }

    func testTheDemoChangesNothing() async throws {
        let m = InstallModel(showing: [:], log: ActivityLog(), toasts: toasts)
        await m.install(app(trust: true), info: info(try await zipOfApp(version: "1.0"), tag: "v1.0"))
        XCTAssertTrue(m.records.isEmpty); XCTAssertTrue(toasts.items.last?.message.contains("demo") == true); XCTAssertFalse(m.installer.basePaths.backups.path.contains("Application Support"))
    }

    func testTheWordsOfTheQuestions() {
        let unsigned = InstallQuestionWords(.findings(["it isn't signed"], canTrust: true), app: "Tool"), flagged = InstallQuestionWords(.findings(["flagged"], canTrust: false), app: "Tool")
        XCTAssertEqual(unsigned.more, "Install and don't ask again for this app"); XCTAssertNil(flagged.more); XCTAssertTrue(flagged.careful); XCTAssertNil(InstallQuestionWords(.quitApp("Tool", canReopen: false), app: "Tool").more)
        let open = InstallQuestionWords(.quitApp("Tool", canReopen: true), app: "Tool")
        XCTAssertEqual(open.okAnswer, .yesAndMore, "opening it again is the main button"); XCTAssertEqual(open.moreAnswer, .yes); XCTAssertEqual(unsigned.okAnswer, .yes); XCTAssertEqual(unsigned.moreAnswer, .yesAndMore)
        XCTAssertEqual(InstallQuestionWords(.package([]), app: "Tool").ok, "Open the installer"); XCTAssertEqual(InstallQuestionWords(.license("Be kind"), app: "Tool").ok, "Agree")
    }
}
