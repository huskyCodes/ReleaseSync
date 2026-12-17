import XCTest
@testable import ReleaseSyncKit

final class LibraryBackupTests: XCTestCase {
    private let then = Timestamp(text: "2026-01-01T00:00:00Z")!, now = Timestamp(text: "2026-02-01T00:00:00Z")!
    private func library(_ repos: [String], group: String? = nil) -> SyncDoc {
        var d = SyncDoc()
        for r in repos { _ = LibraryEdits.addApp(source: "github", owner: "fake", repo: r, in: &d, now: then) }
        if let group { _ = LibraryEdits.addGroup(group, in: &d, now: then) }
        return d
    }

    func testABackupHoldsTheLibraryAndTheSettings() throws {
        let b = LibraryBackup(library: library(["one"], group: "Work"), settings: [JSONMember("ViewMode", .string("List")), JSONMember("BackupKeep", .int(5))])
        XCTAssertEqual(LibraryBackup(text: b.text()), b)
        XCTAssertEqual(LibraryBackup(text: "\u{FEFF}" + b.text()), b)
    }

    func testOlderBackupsWithTheLibraryAloneAreStillRead() {
        let d = library(["one"])
        XCTAssertEqual(LibraryBackup(text: d.text()), LibraryBackup(library: d))
    }

    func testWhatIsntABackupOrComesFromANewerVersionIsRefused() {
        XCTAssertNil(LibraryBackup(text: "fake/one")); XCTAssertNil(LibraryBackup(text: "[]")); XCTAssertNil(LibraryBackup(text: #"{"Format":"releasesync-mac-backup","Version":1}"#))
        XCTAssertNil(LibraryBackup(text: LibraryBackup(library: library(["one"])).text().replacingOccurrences(of: "\"Version\": 1", with: "\"Version\": 9")))
        var newer = library(["one"]); newer.version = 99
        XCTAssertNil(LibraryBackup(text: newer.text()))
    }

    func testAWindowsBackupGivesItsAppsTheTryLaterListAndGroups() throws {
        let apps = "\u{FEFF}" + #"[{"Id":"1","Owner":"Fake","Repo":"One","Source":"github","Group":"Work","Pinned":true,"Mode":"Portable","InstalledVersion":"v1","InstallPath":"C:\\Fake\\one.exe","AddedAt":"2026-01-01T00:00:00Z","ModifiedAt":"2026-01-02T01:00:00+01:00","Note":"mine"},{"Owner":"fake","Repo":"one"},{"Owner":"","Repo":"x"},{"Owner":"g/sub","Repo":"two","Source":"gitlab"}]"#
        let d = try XCTUnwrap(LibraryBackup.windows(apps: apps, tryLater: #"[{"Owner":"fake","Repo":"later","Stars":3}]"#, settings: #"{"CustomGroups":["Work"],"WindowLeft":"NaN","GitHubToken":"never read"}"#))
        XCTAssertEqual(d.apps.map(\.key), ["github:fake/one", "gitlab:g/sub/two"]); XCTAssertTrue(d.apps[0].pinned); XCTAssertEqual(d.apps[0].note, "mine"); XCTAssertEqual(d.apps[0].group, "Work")
        XCTAssertEqual(d.tryLater.map(\.repo), ["later"]); XCTAssertEqual(d.customGroups, ["Work"])
        XCTAssertNil(LibraryBackup.windows(apps: "{}", tryLater: nil, settings: nil)); XCTAssertNil(LibraryBackup.windows(apps: "nonsense", tryLater: nil, settings: nil))
    }

    func testSyncingDoesNotUndoARestore() {
        let copy = library(["kept", "deleted"], group: "Old")
        var current = copy
        _ = LibraryEdits.addApp(source: "github", owner: "fake", repo: "added", in: &current, now: then); _ = LibraryEdits.addGroup("New", in: &current, now: then)
        _ = LibraryEdits.removeApp("github:fake/deleted", in: &current, now: then + Timestamp.days(5))
        _ = LibraryEdits.removeGroup("Old", in: &current, now: then + Timestamp.days(5))
        let synced = current                                        // what the other devices have already been told
        XCTAssertFalse(SyncMerger.merge(copy, synced, now: now).apps.contains { $0.repo == "deleted" }, "put back as it was, the deletion wins again")
        let after = SyncMerger.merge(copy.restored(over: current, now: now), synced, now: now)
        XCTAssertEqual(after.apps.map(\.repo), ["deleted", "kept"]); XCTAssertEqual(after.customGroups, ["Old"])
    }
}
