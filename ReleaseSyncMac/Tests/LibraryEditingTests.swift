import ReleaseSyncKit
import XCTest
@testable import ReleaseSync

@MainActor
final class SettingsStorageTests: XCTestCase {
    func defaults() -> UserDefaults { UserDefaults(suiteName: "ReleaseSyncTests-" + UUID().uuidString)! }

    func testTheDeviceIdIsMadeOnceAndKept() {
        let d = defaults(), a = DeviceIdentity.make(defaults: d, name: "  My Mac "), b = DeviceIdentity.make(defaults: d, name: nil)
        XCTAssertEqual(a.id, b.id); XCTAssertEqual(a.id.count, 32); XCTAssertEqual(a.name, "My Mac"); XCTAssertEqual(b.name, "This Mac"); XCTAssertEqual(a.platform, "Mac")
    }

    func testSyncingIsOffUntilItIsTurnedOnAndSettingsReachTheInstaller() {
        let d = defaults(), p = ViewPrefs(defaults: d)
        XCTAssertEqual(p.syncConfig.mode, .off)
        p.syncMode = .folder; p.syncFolderPath = "/tmp/shared"; p.backupsKept = 5; p.markDownloaded = false; p.verifyDownloads = false; p.installFolder = "/tmp/apps"; p.keepDownloads = true
        let again = ViewPrefs(defaults: d)
        XCTAssertEqual(again.syncConfig, SyncConfig(mode: .folder, folder: URL(fileURLWithPath: "/tmp/shared", isDirectory: true)))
        let chosen = again.installerSettings()
        XCTAssertEqual(chosen.backupsKept, 5); XCTAssertFalse(chosen.markDownloaded); XCTAssertFalse(chosen.verify); XCTAssertTrue(chosen.keepDownloads); XCTAssertEqual(chosen.applicationsFolder?.path, "/tmp/apps")
        XCTAssertNil(chosen.virusTotalKey, "the key never goes through the preferences")
        again.resetPreferences()
        XCTAssertTrue(again.verifyDownloads); XCTAssertEqual(again.backupsKept, 2); XCTAssertEqual(again.syncMode, .folder, "the sync setup is not a preference to reset")
        XCTAssertTrue(ViewPrefs(defaults: d).verifyDownloads)
    }

    func testSettingsCountStraightAwayWithoutARestart() {
        let m = AppModels.blank()
        XCTAssertEqual(m.library.checkConcurrency(), 4); XCTAssertTrue(m.add.installAfterAdding()); XCTAssertFalse(m.add.newAppsIncludePrereleases())
        m.prefs.parallelChecks = 8; m.prefs.installAfterAdding = false; m.prefs.defaultPrereleases = true; m.prefs.syncMode = .gist
        XCTAssertEqual(m.library.checkConcurrency(), 8); XCTAssertFalse(m.add.installAfterAdding()); XCTAssertTrue(m.add.newAppsIncludePrereleases()); XCTAssertEqual(m.library.syncConfig().mode, .gist)
    }

    func testABackupBringsBackTheSettingsButNeverSwitchesOffAProtection() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("RSBackup-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: folder) }
        let m = AppModels.blank(); m.library.load()
        await m.library.edit { LibraryEdits.addApp(source: "github", owner: "fake", repo: "one", in: &$0, now: $1) }
        m.prefs.viewMode = .list; m.prefs.backupsKept = 5; m.prefs.sidebarCollapsed = true; m.prefs.backupFolder = folder.path; m.prefs.installFolder = "/no/such/folder"; m.prefs.verifyDownloads = false; m.prefs.gitHubLogin = "fake-user"
        let problem = await m.scheduler.backUp()
        XCTAssertNil(problem)
        let file = try XCTUnwrap(BackupService.files(in: folder).first), text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(text.contains("VerifyDownloads")); XCTAssertFalse(text.contains("fake-user"))

        let other = AppModels.blank(); other.library.load()
        guard case .backup(var backup, fromWindows: false) = await BackupService.read(file) else { return XCTFail() }
        backup.settings += [JSONMember("VerifyDownloads", .bool(false)), JSONMember("SyncMode", .string("gist"))]
        let failed = await BackupService.restore(backup, to: other.library, other.prefs)
        XCTAssertNil(failed); XCTAssertEqual(other.library.apps.map(\.key), ["github:fake/one"])
        XCTAssertEqual(other.prefs.viewMode, .list); XCTAssertEqual(other.prefs.backupsKept, 5); XCTAssertTrue(other.prefs.sidebarCollapsed); XCTAssertEqual(other.prefs.backupFolder, folder.path)
        XCTAssertTrue(other.prefs.verifyDownloads, "a file can't turn a check off"); XCTAssertEqual(other.prefs.syncMode, .off); XCTAssertNotEqual(other.prefs.installFolder, "/no/such/folder")
    }

    func testAWindowsBackupIsReadWithoutUnpackingIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RSBackup-" + UUID().uuidString, isDirectory: true), inside = root.appendingPathComponent("library", isDirectory: true)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: root) }
        try Data(#"[{"Owner":"fake","Repo":"one","Note":"mine"}]"#.utf8).write(to: inside.appendingPathComponent("apps.json"))
        try Data(#"{"CustomGroups":["Work"]}"#.utf8).write(to: inside.appendingPathComponent("settings.json"))
        let zip = root.appendingPathComponent("ReleaseSync-library-20260101-120000.zip")
        _ = try await ProcessRunner().run("/usr/bin/ditto", ["-c", "-k", "--keepParent", inside.path, zip.path], timeout: 60)
        guard case .backup(let found, fromWindows: true) = await BackupService.read(zip) else { return XCTFail() }
        XCTAssertEqual(found.library.apps.map(\.note), ["mine"]); XCTAssertEqual(found.library.customGroups, ["Work"])
        let list = root.appendingPathComponent("links.txt"); try Data("fake/one".utf8).write(to: list)
        guard case .list("fake/one") = await BackupService.read(list) else { return XCTFail() }
        let other = root.appendingPathComponent("other.zip"); try Data("PK nonsense".utf8).write(to: other)
        guard case .unreadable = await BackupService.read(other) else { return XCTFail() }
    }

    func testABackupThatFailsIsSaidOnce() async {
        let m = AppModels.blank(); m.library.load()
        m.prefs.backupFolder = "/dev/null/nowhere"; m.prefs.backupEveryHours = 1
        let start = Date()
        await m.scheduler.backUpIfDue(now: start); await m.scheduler.backUpIfDue(now: start.addingTimeInterval(7200))
        XCTAssertNotNil(m.scheduler.backupProblem); XCTAssertEqual(m.toasts.items.filter { $0.message.contains("backup") }.count, 1)
    }

    func testBackupsAreMadeWhenDueAndOldOnesOfOursAreCleared() async throws {
        let m = AppModels.blank(); m.library.load()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("RSBackup-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: folder.appendingPathComponent("holiday.json"))
        m.prefs.backupFolder = folder.path; m.prefs.backupKeep = 5
        await m.scheduler.backUpIfDue()
        XCTAssertTrue(BackupService.files(in: folder).isEmpty, "off by default")
        m.prefs.backupEveryHours = 24
        let start = Date()
        await m.scheduler.backUpIfDue(now: start); await m.scheduler.backUpIfDue(now: start.addingTimeInterval(3600))
        XCTAssertEqual(BackupService.files(in: folder).count, 1, "not again an hour later")
        await m.scheduler.backUpIfDue(now: start.addingTimeInterval(90_000))
        XCTAssertEqual(BackupService.files(in: folder).count, 2, "a day later there is a new one")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("holiday.json").path), "other files are never touched")
    }
}
