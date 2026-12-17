import ReleaseSyncKit
import XCTest
@testable import ReleaseSync

/// Earlier versions, moving, removing, source code, installer packages, and what a crash leaves behind.
final class InstallPlacesTests: InstallerTestCase {
    private func put(_ m: MacInstaller, _ version: String) async throws { try await install(m, request(try await zip(makeApp(version: version), as: version + ".zip"), version: "v" + version)) }
    private let quiet: ReportProgress = { _ in }

    // MARK: earlier versions

    func testRestoringSwapsTheTwoVersions() async throws {
        let m = installer(); try await put(m, "1.0"); try await put(m, "2.0")
        let box = try XCTUnwrap(m.backups(for: key).first).item.deletingLastPathComponent()
        let record = try await m.restore(box, key: key, title: "Pixel", progress: quiet) { _ in .yes }
        XCTAssertEqual(record.version, "v1.0"); XCTAssertEqual(version(), "1.0"); XCTAssertEqual(m.backups(for: key).map(\.info.version), ["v2.0"]); assertTidy()
        let saved = await store.record(for: key); XCTAssertEqual(saved?.version, "v1.0")
        guard case .failed = await stopped({ _ = try await m.restore(box, key: key, title: "Pixel", progress: quiet) { _ in .yes } }) else { return XCTFail("it is gone") }
    }

    func testRestoringAsksToQuitAndWorksWithKeepingTurnedOff() async throws {
        let first = installer(); try await put(first, "1.0"); try await put(first, "2.0")
        let m = installer(InstallerSettings(markDownloaded: false, backupsKept: 0), processes: FakeProcesses([4242])), box = m.backups(for: key)[0].item.deletingLastPathComponent()
        let no = await stopped { _ = try await m.restore(box, key: key, title: "Pixel", progress: quiet) { _ in .no } }
        XCTAssertEqual(no, .cancelled); XCTAssertEqual(version(), "2.0")
        _ = try await m.restore(box, key: key, title: "Pixel", progress: quiet) { _ in .yes }
        XCTAssertEqual(version(), "1.0"); XCTAssertEqual(m.backups(for: key).map(\.info.version), ["v2.0"], "the one that was replaced can always be put back")
    }

    func testOnlyTheWantedNumberIsKeptAndOlderOnesStillCount() async throws {
        let m = installer(); for v in ["1.0", "2.0", "3.0", "4.0"] { try await put(m, v) }
        XCTAssertEqual(m.backups(for: key).map(\.info.version), ["v3.0", "v2.0"])
        // made by an earlier ReleaseSync, without a note beside it
        let old = backups.appendingPathComponent(InstallPlanner.safeName(key)).appendingPathComponent("0.9-1700000000"); try fm.createDirectory(at: old, withIntermediateDirectories: true)
        try fm.copyItem(at: makeApp(version: "0.9"), to: old.appendingPathComponent("Pixel.app"))
        XCTAssertEqual(m.backups(for: key).map(\.info.version), ["v3.0", "v2.0", "0.9"])
    }

    // MARK: moving

    func testMovingKeepsTheRecordRight() async throws {
        let m = installer(); try await put(m, "1.0"); let to = at("Elsewhere"); try fm.createDirectory(at: to, withIntermediateDirectories: true)
        let there = await store.record(for: key), record = try XCTUnwrap(there)
        let moved = try await m.move(record, to: to, title: "Pixel", progress: quiet) { _ in .yes }
        XCTAssertEqual(moved.bundlePath, to.appendingPathComponent("Pixel.app").path); XCTAssertTrue(exists(to.appendingPathComponent("Pixel.app/Contents/MacOS/fake"))); XCTAssertNil(version())
        let saved = await store.record(for: key); XCTAssertEqual(saved?.bundlePath, moved.bundlePath)
    }

    func testPlacesAnAppCantMoveTo() async throws {
        let m = installer(); try await put(m, "1.0"); let app = applications.appendingPathComponent("Pixel.app")
        XCTAssertTrue(m.moveProblem(app, to: applications)!.contains("already in that folder")); XCTAssertTrue(m.moveProblem(app, to: app.appendingPathComponent("Contents"))!.contains("inside its current folder"))
        XCTAssertTrue(m.moveProblem(app, to: at("nothing"))!.contains("can't be found"))
        try makeApp(in: "taken"); XCTAssertTrue(m.moveProblem(app, to: at("taken"))!.contains("already has something called"))
        XCTAssertTrue(m.moveProblem(app, to: at("taken/Pixel.app/Contents"))!.contains("inside another app"))
        let locked = at("locked"); try fm.createDirectory(at: locked, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o555])
        XCTAssertTrue(m.moveProblem(app, to: locked)!.contains("can't write")); XCTAssertEqual(version(), "1.0")
    }

    func testMovingToAnotherDiskCopiesChecksAndThenTrashesTheOldOne() async throws {
        let image = root.appendingPathComponent("disk.sparseimage"), mount = at("Disk")
        let made = try await ProcessRunner().run("/usr/bin/hdiutil", ["create", "-quiet", "-size", "20m", "-fs", "HFS+", "-type", "SPARSE", "-volname", "RSOther", image.path], timeout: 120)
        try XCTSkipIf(made.status != 0, "can't make a disk here: \(made.error)")
        try await tool("/usr/bin/hdiutil", ["attach", "-nobrowse", "-quiet", "-mountpoint", mount.path, image.path])
        addTeardownBlock { _ = try? await ProcessRunner().run("/usr/bin/hdiutil", ["detach", mount.path, "-force"], timeout: 60) }
        let m = installer(); try await put(m, "1.0"); let there = await store.record(for: key), record = try XCTUnwrap(there)
        // the old copy can't be taken away: everything stays as it was
        let trash = m.trash; m.trash = { _ in throw CocoaError(.fileWriteNoPermission) }
        guard case .failed = await stopped({ _ = try await m.move(record, to: mount, title: "Pixel", progress: quiet) { _ in .yes } }) else { return XCTFail() }
        XCTAssertEqual(version(), "1.0"); XCTAssertFalse(exists(mount.appendingPathComponent("Pixel.app")))
        m.trash = trash
        let moved = try await m.move(record, to: mount, title: "Pixel", progress: quiet) { _ in .yes }
        XCTAssertEqual(MacInstaller.read(URL(fileURLWithPath: moved.bundlePath)).version, "1.0"); XCTAssertNil(version()); XCTAssertEqual(trashed, ["Pixel.app"])
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: mount.path).contains { $0.hasPrefix(".ReleaseSync") })
    }

    // MARK: removing

    func testUninstallTrashesTheAppAndForgetsIt() async throws {
        let m = installer(); try await put(m, "1.0"); let there = await store.record(for: key), record = try XCTUnwrap(there)
        let left = try await m.uninstall(record, title: "Pixel")
        XCTAssertEqual(left, .init()); XCTAssertEqual(trashed, ["Pixel.app"]); XCTAssertNil(version())
        let gone = await store.record(for: key); XCTAssertNil(gone)
    }

    func testReleaseSyncIsNeverTakenAwayUnderItsOwnFeet() async throws {
        let m = installer(); try await put(m, "1.0"); let there = await store.record(for: key), record = try XCTUnwrap(there); m.ownApp = applications.appendingPathComponent("Pixel.app")
        try fm.createDirectory(at: at("Elsewhere"), withIntermediateDirectories: true)
        let r = request(try await zip(makeApp(version: "2.0"), as: "2.zip"), version: "v2.0")
        guard case .failed = await stopped({ _ = try await m.uninstall(record, title: "Pixel", ask: { _ in .yes }) }) else { return XCTFail() }
        guard case .failed = await stopped({ _ = try await m.move(record, to: at("Elsewhere"), title: "Pixel", progress: quiet) { _ in .yes } }) else { return XCTFail() }
        guard case .failed = await stopped({ try await install(m, r) }) else { return XCTFail() }
        XCTAssertEqual(version(), "1.0"); XCTAssertEqual(trashed, []); assertTidy()
    }

    func testSomethingThatIsntAnAppIsNeverRemoved() async throws {
        let m = installer(), folder = at("Documents"); try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let odd = InstallRecord(key: key, version: "1", bundlePath: folder.path, installedAt: .now(), assetName: "x")
        guard case .failed = await stopped({ _ = try await m.uninstall(odd, title: "Pixel") }) else { return XCTFail() }
        let nowhere = InstallRecord(key: key, version: "1", bundlePath: "", installedAt: .now(), assetName: "x"), left = try await m.uninstall(nowhere, title: "Pixel")
        XCTAssertTrue(left.onlyForgotten); XCTAssertTrue(exists(folder)); XCTAssertEqual(trashed, [])
    }

    // MARK: after a crash

    func testLeftoversOfAnInstallThatWasCutOffAreClearedAway() async throws {
        let m = installer(); try await put(m, "1.0")
        let staging = applications.appendingPathComponent(".ReleaseSync-" + UUID().uuidString, isDirectory: true), other = applications.appendingPathComponent(".ReleaseSync-notes", isDirectory: true)
        try fm.createDirectory(at: staging.appendingPathComponent("replaced"), withIntermediateDirectories: true); try fm.createDirectory(at: other, withIntermediateDirectories: true)
        try fm.moveItem(at: applications.appendingPathComponent("Pixel.app"), to: staging.appendingPathComponent("replaced/Pixel.app"))      // cut off between taking the old one out and putting the new one in
        try fm.createDirectory(at: at("Working/x"), withIntermediateDirectories: true)
        await m.cleanUp()
        XCTAssertEqual(version(), "1.0", "the app is put back"); XCTAssertFalse(exists(staging)); XCTAssertTrue(exists(other), "only folders with ReleaseSync's exact kind of name"); XCTAssertFalse(exists(at("Working/x")))
    }

    // MARK: source code

    private func code(_ files: [String: String], as name: String) async throws -> URL {
        let folder = at("code-" + UUID().uuidString).appendingPathComponent("pixel-abc123")
        for (path, text) in files { let f = folder.appendingPathComponent(path); try fm.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true); try text.write(to: f, atomically: true, encoding: .utf8) }
        return try await zip(folder, as: name)
    }

    func testSourceCodeGoesIntoItsOwnFolderAndTheOwnFilesOfThePersonStay() async throws {
        let m = installer(), one = try await code(["readme": "1", "old": "1", "Evil.app/Contents/Info.plist": "x"], as: "a.zip"), two = try await code(["readme": "2", "mine": "theirs"], as: "b.zip")
        let first = try await install(m, request(one, version: "main@1111111", source: true)), folder = at("ReleaseSync Source/pixel")
        XCTAssertEqual(first.record?.bundlePath, folder.path); XCTAssertEqual(first.record?.isSource, true); XCTAssertNil(first.record?.bundleId); XCTAssertTrue(exists(folder.appendingPathComponent("readme")), "without the extra folder of the archive")
        XCTAssertEqual(try? fm.contentsOfDirectory(atPath: applications.path), [], "nothing in it is an app")
        try "mine".write(to: folder.appendingPathComponent("mine"), atomically: true, encoding: .utf8)
        let second = try await install(m, request(two, version: "main@2222222", source: true))
        func text(_ n: String) -> String? { try? String(contentsOf: folder.appendingPathComponent(n), encoding: .utf8) }
        XCTAssertEqual(text("readme"), "2"); XCTAssertNil(text("old")); XCTAssertEqual(text("mine"), "mine"); XCTAssertTrue(second.warning?.contains("1 file of your own") == true)

        let back = try await m.restore(m.backups(for: key)[0].item.deletingLastPathComponent(), key: key, title: "Pixel", progress: quiet) { _ in .yes }
        XCTAssertEqual(back.version, "main@1111111"); XCTAssertEqual(text("readme"), "1"); XCTAssertEqual(text("old"), "1"); XCTAssertEqual(text("mine"), "mine"); XCTAssertEqual(m.backups(for: key).map(\.info.version), ["main@2222222"])

        let to = at("Code"); try fm.createDirectory(at: to, withIntermediateDirectories: true)
        let moved = try await m.move(back, to: to, title: "Pixel", progress: quiet) { _ in .yes }
        let left = try await m.uninstall(moved, title: "Pixel")
        XCTAssertEqual(left.othersLeft, 1); XCTAssertEqual(InstallManifest.list(to.appendingPathComponent("pixel")), ["mine"]); XCTAssertEqual(trashed, ["pixel"])
    }

    func testSourceCodeCanGoToAChosenFolderAndLinksOutOfItAreLeftOut() async throws {
        let folder = at("made/pixel-1"); try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try "x".write(to: folder.appendingPathComponent("a"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(atPath: folder.appendingPathComponent("out").path, withDestinationPath: "/etc/passwd"); try fm.createSymbolicLink(atPath: folder.appendingPathComponent("in").path, withDestinationPath: "a")
        let r = try await install(installer(), request(try await zip(folder), source: true).with { $0.folder = at("Chosen") })
        XCTAssertEqual(r.record?.bundlePath, at("Chosen").path); XCTAssertEqual(InstallManifest.list(at("Chosen")), ["a", "in"])
    }

    func testTwoProjectsWithOneNameGetTwoFolders() async throws {
        let z = try await code(["a": "1"], as: "a.zip"), m = installer()
        try await install(m, request(z, source: true))
        let r = try await install(m, request(z, source: true).with { $0.key = "github:other/pixel"; $0.owner = "other" })
        XCTAssertEqual(r.record?.bundlePath, at("ReleaseSync Source/pixel (other)").path)
    }

    // MARK: installer packages

    /// Stands in for macOS Installer: what happens when the package is opened is up to the test.
    private func package(_ opened: @escaping @Sendable () throws -> Void) async throws -> (MacInstaller, MacInstaller.Request) {
        try makeApp(in: "pkgroot/Applications"); let file = try served("Pixel.pkg")
        try await tool("/usr/bin/pkgbuild", ["--quiet", "--root", at("pkgroot").path, "--identifier", "test.releasesync.pkg", "--version", "1.0", "--install-location", "/", file.path])
        return (installer(runner: FakeRunner { name, arguments in
            guard name == "open" else { return nil }
            XCTAssertEqual(arguments.prefix(4), ["-n", "-W", "-a", "Installer"]); try opened()
            return ProcessResult(status: 0, output: "", error: "")
        }), request(file))
    }

    func testAPackageIsAlwaysAskedAboutAndThenFound() async throws {
        let apps = applications, source = at("pkgroot/Applications/Pixel.app")
        let (m, r) = try await package { try FileManager.default.copyItem(at: source, to: apps.appendingPathComponent("Pixel.app")) }
        let asked = Calls()
        let result = try await m.install(r, progress: { _ in }) { q in if case .package(let f) = q { asked.add(f) }; return .yes }
        XCTAssertEqual(asked.all, [[]], "asked, although this app is trusted unsigned"); XCTAssertEqual(result.record?.bundlePath, apps.appendingPathComponent("Pixel.app").path); XCTAssertEqual(result.record?.bundleVersion, "1.0")
        XCTAssertEqual(result.assessment?.signature, .unsigned); XCTAssertNil(result.handedOff); assertTidy()
        let alone = r.with { $0.unattended = true }
        guard case .needsPerson = await stopped({ try await install(m, alone) }) else { return XCTFail() }
    }

    func testAPackageThatWasClosedWithoutInstallingIsSaidHonestly() async throws {
        let (m, r) = try await package {}
        let result = try await install(m, r)
        XCTAssertNil(result.record); XCTAssertTrue(result.handedOff?.contains("couldn't see") == true)
        let saved = await store.record(for: key); XCTAssertNil(saved)
    }

    func testAppsInAPackagesListOfFiles() {
        XCTAssertEqual(MacInstaller.apps(in: ".\n./Applications\n./Applications/A.app\n./Applications/A.app/Contents/Helper.app\n./../B.app\n./usr/local/bin/x"), ["Applications/A.app"])
    }
}

extension MacInstaller.Request {
    func with(_ change: (inout MacInstaller.Request) -> Void) -> MacInstaller.Request { var r = self; change(&r); return r }
}
