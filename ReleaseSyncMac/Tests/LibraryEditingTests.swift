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
