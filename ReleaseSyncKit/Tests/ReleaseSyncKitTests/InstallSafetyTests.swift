import XCTest
@testable import ReleaseSyncKit

final class InstallSafetyTests: XCTestCase {
    var root: URL!
    var fm: FileManager { .default }
    override func setUp() { root = fm.temporaryDirectory.appendingPathComponent("RSKit-" + UUID().uuidString, isDirectory: true); try? fm.createDirectory(at: root, withIntermediateDirectories: true) }
    override func tearDown() { try? fm.removeItem(at: root) }

    // MARK: archives
    func listing(_ rows: [(Character, String, String?)]) -> ArchiveListing? {
        let names = rows.map(\.1).joined(separator: "\n")
        let long = rows.map { t, n, to in "\(t)rw-r--r--  0 0      0           7 Dec 31  1969 \(n)" + (to.map { (t == "h" ? " link to " : " -> ") + $0 } ?? "") }.joined(separator: "\n")
        return ArchiveListing(names: names, long: long)
    }

    func testAnOrdinaryArchiveIsFine() throws {
        let l = try XCTUnwrap(listing([("d", "Foo.app/", nil), ("-", "Foo.app/a -> b.txt", nil), ("l", "Foo.app/Contents/Frameworks/X.framework/X", "Versions/Current/X"), ("l", "Foo.app/Contents/y", "../z")]))
        XCTAssertNil(l.problem()); XCTAssertEqual(l.totalSize, 28); XCTAssertNil(l.entries[1].target)
    }

    func testAnythingThatReachesOutIsRefused() throws {
        for bad: (Character, String, String?) in [("-", "../evil", nil), ("-", "/etc/evil", nil), ("-", "a/../../evil", nil), ("l", "a/x", "/etc"), ("l", "a/x", "../../etc"), ("l", "a/x", "b/../../../etc"),
                                                  ("h", "a/x", "../../hard"), ("h", "a/x", "/etc/passwd"), ("p", "fifo", nil), ("c", "dev", nil)] {
            XCTAssertNotNil(try XCTUnwrap(listing([bad])).problem(), "\(bad)")
        }
        XCTAssertNil(try XCTUnwrap(listing([("l", "a/x", "/etc")])).problem(links: false), "source code has its links looked at afterwards")
        XCTAssertNil(ArchiveListing(names: "a\nb", long: "-rw-r--r--  0 0 0 7 Dec 31 1969 a"), "two lists that don't agree aren't trusted")
        XCTAssertNil(ArchiveListing(names: "a", long: "-rw-r--r--  0 0 0 7 Dec 31 1969 b"))
    }

    // MARK: source code folders
    func write(_ path: String, _ text: String, in folder: URL) throws {
        let f = folder.appendingPathComponent(path)
        try fm.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: f, atomically: true, encoding: .utf8)
    }
    func read(_ path: String, in folder: URL) -> String? { try? String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8) }

    func testOnlyFilesReleaseSyncPutThereAreReplacedOrRemoved() throws {
        let one = root.appendingPathComponent("one"), two = root.appendingPathComponent("two"), target = root.appendingPathComponent("target")
        try write("readme", "1", in: one); try write("old/gone", "1", in: one); try write("src/a", "1", in: one)
        try write("readme", "2", in: two); try write("src/a", "2", in: two); try write("notes", "theirs", in: two)
        let first = try InstallManifest.apply(one, to: target, previous: [], before: root.appendingPathComponent("before1"))
        XCTAssertEqual(first, .init(files: ["old/gone", "readme", "src/a"], kept: 0))
        try write("notes", "mine", in: target); try write("src/mine", "mine", in: target)
        let second = try InstallManifest.apply(two, to: target, previous: first.files, before: root.appendingPathComponent("before2"))
        XCTAssertEqual(second, .init(files: ["readme", "src/a"], kept: 1))
        XCTAssertEqual(read("readme", in: target), "2"); XCTAssertEqual(read("notes", in: target), "mine"); XCTAssertEqual(read("src/mine", in: target), "mine")
        XCTAssertFalse(fm.fileExists(atPath: target.appendingPathComponent("old").path), "a file that is no longer part of it goes, and its empty folder")
        XCTAssertEqual(InstallManifest.takeOut(second.files, of: target), 0)
        XCTAssertEqual(InstallManifest.list(target), ["notes", "src/mine"])
    }

    func testAFailureHalfWayPutsEverythingBack() throws {
        let one = root.appendingPathComponent("one"), two = root.appendingPathComponent("two"), target = root.appendingPathComponent("target")
        try write("a", "1", in: one); try write("gone", "1", in: one); try write("a", "2", in: two); try write("b/c", "2", in: two); try write("z", "2", in: two)
        let first = try InstallManifest.apply(one, to: target, previous: [], before: root.appendingPathComponent("b1"))
        try write("b", "a file where the new code has a folder", in: target)
        // "b" is the person's file, so "b/c" can't go there and is left out; an unreadable file then stops the rest
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: two.appendingPathComponent("z").path)
        XCTAssertThrowsError(try InstallManifest.apply(two, to: target, previous: first.files, before: root.appendingPathComponent("b2")))
        XCTAssertEqual(InstallManifest.list(target), ["a", "b", "gone"]); XCTAssertEqual(read("a", in: target), "1"); XCTAssertEqual(read("gone", in: target), "1")
    }

    func testNothingIsWrittenOrRemovedThroughALink() throws {
        let outside = root.appendingPathComponent("outside"), target = root.appendingPathComponent("target"), new = root.appendingPathComponent("new")
        try write("a", "precious", in: outside); try write("dir/a", "evil", in: new)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: target.appendingPathComponent("dir"), withDestinationURL: outside)
        XCTAssertEqual(try InstallManifest.apply(new, to: target, previous: ["dir/a"], before: root.appendingPathComponent("before3")).kept, 1)
        InstallManifest.takeOut(["dir/a", "../outside/a"], of: target)
        XCTAssertEqual(read("a", in: outside), "precious")
    }

    func testTheListBelongsToOneAppAndOneFolder() throws {
        let m = InstallManifest(store: root.appendingPathComponent("lists")), folder = root.appendingPathComponent("x")
        try m.save("github:a/b", folder: folder, files: ["ok", "../no", "/no"])
        XCTAssertEqual(m.files("github:a/b", in: folder), ["ok"]); XCTAssertNil(m.files("github:a/b", in: root)); XCTAssertNil(m.files("github:a/c", in: folder))
        m.rekey(from: "github:a/b", to: "github:a/c")
        XCTAssertNil(m.files("github:a/b", in: folder)); XCTAssertEqual(m.files("github:a/c", in: folder), ["ok"])
    }

    func testASourceFolderIsNeverSomethingMacOSWouldOpenAsAnApp() {
        XCTAssertEqual(InstallPlanner.sourceFolderName("evil.app"), "evil.app source"); XCTAssertEqual(InstallPlanner.sourceFolderName("next.js"), "next.js")
    }

    func testHiddenCharactersDontDisguiseAName() { XCTAssertFalse(InstallPlanner.safeName("Foo\u{202E}gpj.app").unicodeScalars.contains("\u{202E}")) }

    func testAppsForANewerMacAreNoticed() {
        let mac = OperatingSystemVersion(majorVersion: 14, minorVersion: 2, patchVersion: 0)
        XCTAssertTrue(InstallPlanner.needsNewerMac(minimum: "15.0", mac: mac)); XCTAssertTrue(InstallPlanner.needsNewerMac(minimum: "14.2.1", mac: mac))
        XCTAssertFalse(InstallPlanner.needsNewerMac(minimum: "14.2", mac: mac)); XCTAssertFalse(InstallPlanner.needsNewerMac(minimum: nil, mac: mac))
    }

    // MARK: records
    func testRecordsMoveToANewKeyAndFoldersAreKept() async throws {
        let store = InstallStore(url: root.appendingPathComponent("installs.json"))
        try await store.set(InstallRecord(key: "a", version: "1", bundlePath: "/x/A.app", installedAt: .now(), assetName: "a"))
        try await store.rekey(from: "a", to: "b")
        let all = await store.all(); XCTAssertEqual(all.keys.sorted(), ["b"]); XCTAssertEqual(all["b"]?.key, "b")
        try await store.setFolders(["b": "/Some/Folder"])
        let again = await InstallStore(url: root.appendingPathComponent("installs.json")).folders(); XCTAssertEqual(again, ["b": "/Some/Folder"])
    }

    // MARK: checks
    func attestation(_ repository: String) -> String {
        let statement = #"{"predicate":{"buildDefinition":{"externalParameters":{"workflow":{"repository":"\#(repository)","path":".github/workflows/release.yml"}}}}}"#
        return #"{"attestations":[{"bundle":{"dsseEnvelope":{"payload":"\#(Data(statement.utf8).base64EncodedString())"}}}]}"#
    }
    func testBuildRecordsAreRead() {
        XCTAssertEqual(Provenance.parse(attestation("https://github.com/Fake/Tool"), owner: "fake", repo: "tool"), Provenance(text: "GitHub records it was built from Fake/Tool by .github/workflows/release.yml"))
        XCTAssertEqual(Provenance.parse(attestation("https://github.com/evil/tool"), owner: "fake", repo: "tool")?.mismatch, true)
        XCTAssertEqual(Provenance.parse(#"{"attestations":[{"bundle_url":"https://e.test/x"}]}"#, owner: "fake", repo: "tool")?.text, "GitHub holds a signed build record for this file from fake/tool")
        XCTAssertNil(Provenance.parse(#"{"attestations":[]}"#, owner: "fake", repo: "tool")); XCTAssertNil(Provenance.parse("nonsense", owner: "fake", repo: "tool"))
    }

    func testWhatAlwaysAsks() {
        var a = Assessment(signature: .signed, gatekeeperAccepts: true, notarized: true, checksumMatched: true)
        a.provenance = Provenance(mismatch: true, text: "its build record says it was built from a different repository (evil/tool)")
        XCTAssertEqual(a.verdict(trustUnsigned: true), .confirm([a.provenance!.text]))
        a.provenance = nil; a.differentSigner = true
        XCTAssertNotEqual(a.verdict(trustUnsigned: true), .ok)
    }

    func testTurnedOffChecksAreNotCalledAnythingElse() {
        let off = Assessment(signature: .notChecked, gatekeeperAccepts: false, notarized: false)
        XCTAssertEqual(off.verdict(trustUnsigned: false), .ok); XCTAssertEqual(off.summary, "not checked, because checking downloads is turned off")
        var code = Assessment(signature: .notChecked, gatekeeperAccepts: false, notarized: false, checksumMatched: true); code.subject = .source
        XCTAssertEqual(code.summary, "source code, checksum verified"); XCTAssertEqual(code.verdict(trustUnsigned: false), .ok)
    }

    func testPackageSignaturesAreRead() {
        XCTAssertEqual(Assessment.package(exitStatus: 1, output: "Package \"a.pkg\":\n   Status: no signature\n").signature, .unsigned)
        let ok = Assessment.package(exitStatus: 0, output: "Package \"a.pkg\":\n   Status: signed by a developer certificate issued by Apple for distribution\n   Certificate Chain:\n    1. Developer ID Installer: Example Ltd (ABCDE12345)\n       Expires: x\n")
        XCTAssertEqual(ok.signature, .signed); XCTAssertEqual(ok.signer, "Developer ID Installer: Example Ltd (ABCDE12345)")
        XCTAssertEqual(Assessment.package(exitStatus: 1, output: "Status: package is invalid (checksum did not verify)").signature, .invalid)
        XCTAssertEqual(Assessment.team(fromCodesignDisplay: "TeamIdentifier=ABCDE12345\n"), "ABCDE12345"); XCTAssertNil(Assessment.team(fromCodesignDisplay: "TeamIdentifier=not set\n"))
    }
}
