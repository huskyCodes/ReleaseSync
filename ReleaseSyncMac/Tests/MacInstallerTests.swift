import ReleaseSyncKit
import XCTest
@testable import ReleaseSync

/// Downloading, checking, unpacking and putting an app in place.
final class MacInstallerTests: InstallerTestCase {
    func testAnUnsignedAppInAZipAsksFirstAndThenInstalls() async throws {
        let z = try await zip(makeApp()), asked = Calls()
        let result = try await installer().install(request(z, trust: false), progress: { _ in }) { q in if case .findings(let f, canTrust: true) = q { asked.add(f) }; return .yes }
        XCTAssertEqual(asked.all.count, 1); XCTAssertTrue(asked.all[0].joined().contains("isn't signed"))
        let record = try XCTUnwrap(result.record), app = applications.appendingPathComponent("Pixel.app")
        XCTAssertEqual(record.bundlePath, app.path); XCTAssertEqual(record.bundleVersion, "1.0"); XCTAssertEqual(record.version, "v1.0"); XCTAssertEqual(record.bundleId, "test.releasesync.fake")
        XCTAssertTrue(fm.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/fake").path), "permissions are kept")
        let saved = await store.record(for: key)
        XCTAssertEqual(saved?.assetName, "Pixel-mac.zip"); XCTAssertTrue(saved?.verifyNote?.contains("not signed") == true)
        assertTidy()
    }

    func testSayingNoInstallsNothing() async throws {
        let z = try await zip(makeApp()), m = installer(), r = request(z, trust: false)
        let e = await stopped { try await install(m, r, answer: .no) }
        XCTAssertEqual(e, .cancelled); XCTAssertNil(version()); assertTidy()
    }

    func testNobodyThereMeansAnythingNeedingAnAnswerIsSkippedAndTrustedAppsSkipTheQuestion() async throws {
        let z = try await zip(makeApp())
        do { _ = try await installer().install(request(z, trust: false, unattended: true), progress: { _ in }) { _ in XCTFail("nobody to ask"); return .yes }; XCTFail() }
        catch InstallError.needsPerson {}
        XCTAssertNil(version())
        _ = try await installer().install(request(z), progress: { _ in }) { _ in XCTFail("the person said not to ask again for this app"); return .no }
        XCTAssertEqual(version(), "1.0")
    }

    func testAWrongChecksumStopsEverything() async throws {
        let z = try await zip(makeApp()), m = installer(), r = request(z, digest: "sha256:" + String(repeating: "0", count: 64))
        guard case .blocked(let why) = await stopped({ try await install(m, r) }) else { return XCTFail() }
        XCTAssertTrue(why.contains("checksum")); XCTAssertNil(version()); assertTidy()
    }

    func testARightChecksumFromTheProjectsOwnFileIsUsed() async throws {
        let z = try await zip(makeApp()), sha = try FileHash.sha256(of: z)
        var r = request(z); r.siblings = [AssetInfo(name: "SHA256SUMS", url: "https://example.test/SHA256SUMS")]
        let good = try await install(installer(downloader: LocalDownloader(checksumTexts: ["SHA256SUMS": "\(sha)  Pixel-mac.zip\n"])), r)
        XCTAssertEqual(good.assessment?.checksumMatched, true); XCTAssertTrue(good.assessment?.summary.contains("checksum verified (SHA256SUMS)") == true)
        let wrong = installer(downloader: LocalDownloader(checksumTexts: ["SHA256SUMS": "\(String(repeating: "1", count: 64))  Pixel-mac.zip\n"])), again = r
        guard case .blocked = await stopped({ try await install(wrong, again) }) else { return XCTFail() }
    }

    func testChecksTurnedOffAreSaidToBeOff() async throws {
        let z = try await zip(makeApp())
        let result = try await installer(InstallerSettings(markDownloaded: false, verify: false)).install(request(z, trust: false), progress: { _ in }) { _ in XCTFail(); return .no }
        XCTAssertEqual(result.record?.verifyNote, "not checked, because checking downloads is turned off")
    }

    func testVirusTotalAndForeignBuildRecordsAlwaysAsk() async throws {
        let z = try await zip(makeApp()), asked = Calls()
        var settings = InstallerSettings(markDownloaded: false); settings.virusTotalKey = "fake-key"
        let m = installer(settings, downloader: LocalDownloader(virusTotalAnswer: VirusTotalResult(malicious: 3, total: 70)))
        let statement = Data(#"{"predicate":{"buildDefinition":{"externalParameters":{"workflow":{"repository":"https://github.com/evil/pixel","path":"x.yml"}}}}}"#.utf8).base64EncodedString()
        m.buildRecords = { owner, repo, sha in XCTAssertEqual(sha.count, 64); return owner == "fake" && repo == "pixel" ? #"{"attestations":[{"bundle":{"dsseEnvelope":{"payload":"\#(statement)"}}}]}"# : nil }
        let r = request(z)
        do { _ = try await m.install(r, progress: { _ in }) { q in if case .findings(let f, canTrust: false) = q { asked.add(f) }; return .no }; XCTFail() } catch InstallError.cancelled {}
        XCTAssertEqual(asked.all.first?.count, 2); XCTAssertTrue(asked.all.first?.joined().contains("3 of 70") == true)
        let alone = request(z, unattended: true)
        guard case .needsPerson = await stopped({ try await install(m, alone) }) else { return XCTFail() }
    }

    func testAnUpdateKeepsTheOldVersionAside() async throws {
        let m = installer(), z1 = try await zip(makeApp(version: "1.0"), as: "1.zip"), z2 = try await zip(makeApp(version: "2.0"), as: "2.zip")
        try await install(m, request(z1)); let second = try await install(m, request(z2, version: "v2.0"))
        XCTAssertEqual(second.record?.bundleVersion, "2.0"); XCTAssertEqual(version(), "2.0")
        let kept = m.backups(for: key)
        XCTAssertEqual(kept.map(\.info.version), ["v1.0"]); XCTAssertEqual(MacInstaller.read(kept[0].item).version, "1.0")
        assertTidy()
    }

    func testAnUpdateWithAnotherNameDoesntLeaveTheOldAppBehind() async throws {
        let m = installer(), z1 = try await zip(makeApp(named: "Pixel 1"), as: "1.zip"), z2 = try await zip(makeApp(named: "Pixel 2", version: "2.0"), as: "2.zip")
        try await install(m, request(z1)); let r = try await install(m, request(z2, version: "v2.0"))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: applications.path), ["Pixel 2.app"]); XCTAssertEqual(r.record?.bundlePath.hasSuffix("Pixel 2.app"), true)
        XCTAssertEqual(m.backups(for: key).map(\.item.lastPathComponent), ["Pixel 1.app"])
    }

    func testAnUpdateStaysWhereTheAppIsAndANewAppGoesToItsChosenFolder() async throws {
        let m = installer(), z1 = try await zip(makeApp(), as: "1.zip"), z2 = try await zip(makeApp(version: "2.0"), as: "2.zip")
        let first = try await install(m, request(z1, folder: at("Mine"))), second = try await install(m, request(z2, version: "v2.0", folder: at("Other")))
        XCTAssertEqual(first.record?.bundlePath, at("Mine").appendingPathComponent("Pixel.app").path); XCTAssertEqual(second.record?.bundlePath, first.record?.bundlePath)
        XCTAssertFalse(exists(at("Other")))
    }

    // MARK: apps that aren't this one

    func testADownloadCantTakeAnotherAppsPlace() async throws {
        let m = installer(), z = try await zip(makeApp(named: "Notes", id: "test.evil"))
        try makeApp(named: "Notes", in: "Applications", id: "test.someone.else", version: "7")
        let r = request(z)
        guard case .blocked(let why) = await stopped({ try await install(m, r) }) else { return XCTFail() }
        XCTAssertTrue(why.contains("different app")); XCTAssertEqual(version("Notes.app"), "7"); assertTidy()
        // even with the same identifier, when it belongs to another project in the library
        try await m.store.set(InstallRecord(key: "github:fake/notes", version: "7", bundlePath: applications.appendingPathComponent("Notes.app").path, installedAt: .now(), assetName: "x"))
        let same = request(try await zip(makeApp(named: "Notes", id: "test.someone.else"), as: "n.zip"))
        guard case .blocked = await stopped({ try await install(m, same) }) else { return XCTFail() }
        XCTAssertEqual(version("Notes.app"), "7")
    }

    func testTheSameAppThatWasAlreadyThereIsReplacedAndKept() async throws {
        try makeApp(in: "Applications", version: "0.5")
        let m = installer(InstallerSettings(markDownloaded: false, backupsKept: 0)), z = try await zip(makeApp())
        try await install(m, request(z))
        XCTAssertEqual(version(), "1.0"); XCTAssertEqual(trashed, ["Pixel.app"], "ReleaseSync didn't put it there, so it is never thrown away for good")
    }

    func testAnAppForANewerMacOSIsRefused() async throws {
        let m = installer(), r = request(try await zip(makeApp(extra: ["LSMinimumSystemVersion": "99.0"])))
        guard case .failed(let why) = await stopped({ try await install(m, r) }) else { return XCTFail() }
        XCTAssertTrue(why.contains("needs macOS 99.0")); XCTAssertNil(version()); assertTidy()
    }

    // MARK: hostile archives

    func testAZipWithALinkLeadingOutsideIsRefused() async throws {
        let m = installer(), app = try makeApp()
        try fm.createSymbolicLink(atPath: app.appendingPathComponent("Contents/escape").path, withDestinationPath: "/etc")
        let r = request(try await zip(app))
        guard case .blocked = await stopped({ try await install(m, r) }) else { return XCTFail() }
        XCTAssertNil(version()); assertTidy()
        let ok = try makeApp()      // a link that stays inside the app is normal (frameworks use them)
        try fm.createSymbolicLink(atPath: ok.appendingPathComponent("Contents/Current").path, withDestinationPath: "MacOS")
        try await install(m, request(try await zip(ok, as: "ok.zip")))
        XCTAssertEqual(version(), "1.0")
    }

    func testAnArchiveThatWritesOutsideIsNeverUnpacked() async throws {
        let m = installer()
        for (name, entry) in [("up.tar.gz", "../../../evil.txt"), ("abs.tar.gz", "/private/tmp/rs-evil.txt")] {
            let file = try served(name), src = at("evil"); try fm.createDirectory(at: src, withIntermediateDirectories: true)
            try "evil".write(to: src.appendingPathComponent("x"), atomically: true, encoding: .utf8)
            try await tool("/usr/bin/tar", ["-czPf", file.path, "-C", src.path, "-s", "|^x$|\(entry)|", "x"])
            let r = request(file)
            guard case .blocked = await stopped({ try await install(m, r) }) else { XCTFail(name); continue }
        }
        XCTAssertEqual(fm.enumerator(atPath: root.path)?.compactMap { $0 as? String }.contains { $0.hasSuffix("evil.txt") }, false); assertTidy()
    }

    func testAnAppThatIsReallyALinkIsIgnored() async throws {
        let m = installer(), folder = at("links"); try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: folder.appendingPathComponent("Pixel.app").path, withDestinationPath: "/System/Applications/Calculator.app")
        let r = request(try await diskImage(folder))
        guard case .failed(let why) = await stopped({ try await install(m, r) }) else { return XCTFail() }
        XCTAssertTrue(why.contains("no app inside")); assertTidy()
    }

    // MARK: formats

    func testCompressedTarFilesInstall() async throws {
        for (name, flag) in [("Pixel.app.tar.gz", "-czf"), ("Pixel-macos.tar.xz", "-cJf"), ("Pixel-macos.tar.bz2", "-cjf")] {
            let app = try makeApp(), file = try served(name)
            try await tool("/usr/bin/tar", [flag, file.path, "-C", app.deletingLastPathComponent().path, "Pixel.app"])
            let r = try await install(installer(), request(file, version: name))
            XCTAssertEqual(r.record?.version, name); XCTAssertTrue(fm.isExecutableFile(atPath: applications.appendingPathComponent("Pixel.app/Contents/MacOS/fake").path))
        }
        assertTidy()
    }

    func testAnAppInsideOneFolderIsFound() async throws {
        let app = try makeApp(in: "outer/Pixel 1.0"), z = try await zip(app.deletingLastPathComponent())
        try await install(installer(), request(z)); XCTAssertEqual(version(), "1.0")
    }

    func testADiskImageIsOpenedCopiedAndEjected() async throws {
        try makeApp(in: "dmgsrc"); try "read me".write(to: at("dmgsrc").appendingPathComponent("README.txt"), atomically: true, encoding: .utf8)
        let result = try await install(installer(), request(try await diskImage(at("dmgsrc"))))
        XCTAssertEqual(result.record?.bundleVersion, "1.0"); XCTAssertEqual(version(), "1.0")
        let mounted = try await ProcessRunner().run("/sbin/mount", [], timeout: 10)
        XCTAssertFalse(mounted.output.contains(root.lastPathComponent), "the disk image is ejected afterwards"); assertTidy()
    }

    func testALicenseIsShownAndHasToBeAccepted() async throws {
        try makeApp(in: "dmgsrc")
        let dmg = try await diskImage(at("dmgsrc"))
        // the license comes as old-style resources, which `udifrez` puts into an image
        var lpic = Data([0, 0, 0, 1, 0, 0, 0, 0, 0, 0]); lpic.append(contentsOf: [0, 0])
        func item(_ data: Data, _ id: String, _ name: String) -> [String: Any] { ["Attributes": "0x0000", "Data": data, "ID": id, "Name": name] }
        var strings = Data([0, 9]); for s in ["English", "Agree", "Disagree", "Print", "Save…", "Please read", "Title", "x", "y"] { let d = s.data(using: .macOSRoman)!; strings.append(UInt8(d.count)); strings.append(d) }
        let plist: [String: Any] = ["LPic": [item(lpic, "5000", "")], "STR#": [item(strings, "5000", "English")], "TEXT": [item("Be kind.\rShare it.".data(using: .macOSRoman)!, "5000", "English")]]
        let xml = root.appendingPathComponent("license.xml"); try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: xml)
        let made = try await ProcessRunner().run("/usr/bin/hdiutil", ["udifrez", "-xml", xml.path, "-replaceall", dmg.path], timeout: 60)
        try XCTSkipIf(made.status != 0, "this macOS can't add a license: \(made.error)")
        let m = installer(), r = request(dmg), shown = Calls()
        do { _ = try await m.install(r, progress: { _ in }) { q in if case .license(let t) = q { shown.add([t]) }; return .no }; XCTFail() } catch InstallError.cancelled {}
        XCTAssertEqual(shown.all, [["Be kind.\nShare it."]]); XCTAssertNil(version())
        let alone = request(dmg, unattended: true)
        guard case .needsPerson = await stopped({ try await install(m, alone) }) else { return XCTFail() }
        try await install(m, r); XCTAssertEqual(version(), "1.0"); assertTidy()
    }

    // MARK: open apps

    func testAnOpenAppIsAskedToQuitFirst() async throws {
        let old = try await zip(makeApp(), as: "1.zip"), new = request(try await zip(makeApp(version: "2.0"), as: "2.zip"), version: "v2.0")
        try await install(installer(), request(old))
        let running = FakeProcesses([4242]), m = installer(processes: running)
        let e = await stopped { try await install(m, new, answer: .no) }
        XCTAssertEqual(e, .cancelled); XCTAssertEqual(running.asked, 0); XCTAssertEqual(version(), "1.0")
        var alone = new; alone.unattended = true; let quiet = alone
        guard case .skipped(let why) = await stopped({ try await install(m, quiet) }) else { return XCTFail() }
        XCTAssertTrue(why.contains("after you close it"))
        try await install(m, new); XCTAssertEqual(running.asked, 1); XCTAssertEqual(version(), "2.0")

        let stubborn = installer(processes: FakeProcesses([4242], refuses: true))
        guard case .failed(let words) = await stopped({ try await install(stubborn, new) }) else { return XCTFail() }
        XCTAssertTrue(words.contains("didn't quit")); assertTidy()
    }

    func testRunningProgramsAreFoundByWhereTheyAreAndNotByAName() async throws {
        let app = try makeApp(in: "running", id: "com.apple.finder")      // claims to be Finder, which is always open
        let before = await SystemProcesses().running(in: app, bundleId: "com.apple.finder")
        XCTAssertEqual(before, [], "an app can't get Finder closed by using its identifier")
        let exe = app.appendingPathComponent("Contents/MacOS/sleeper"); try fm.copyItem(atPath: "/bin/sleep", toPath: exe.path)
        try await tool("/usr/bin/codesign", ["-f", "-s", "-", exe.path])
        let p = Process(); p.executableURL = exe; p.arguments = ["30"]; try p.run(); defer { p.terminate() }
        let found = await SystemProcesses().running(in: app, bundleId: nil)
        XCTAssertEqual(found, [p.processIdentifier])
        await SystemProcesses().askToQuit(found); p.waitUntilExit()
        let after = await SystemProcesses().running(in: app, bundleId: nil); XCTAssertEqual(after, [])
    }

    // MARK: stopping and failing

    func testCancellingWhileDownloadingLeavesNothing() async throws {
        let m = installer(downloader: LocalDownloader(pause: .seconds(30))), r = request(try await zip(makeApp()))
        let task = Task { try await m.install(r, progress: { _ in }, ask: { _ in .yes }) }
        try await Task.sleep(for: .milliseconds(200)); task.cancel()
        let e = await stopped { _ = try await task.value }
        XCTAssertEqual(e, .cancelled); XCTAssertNil(version()); assertTidy()
    }

    func testCancellingStopsTheToolThatIsRunning() async throws {
        let task = Task { try await ProcessRunner().run("/bin/sleep", ["30"], timeout: 60) }, start = Date()
        try await Task.sleep(for: .milliseconds(150)); task.cancel()
        do { _ = try await task.value; XCTFail() } catch is CancellationError {}
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testCancellingWhileADiskImageIsOpenEjectsIt() async throws {
        try makeApp(in: "dmgsrc"); let r = request(try await diskImage(at("dmgsrc")))
        let m = installer(runner: FakeRunner { name, arguments in if name == "codesign" { try await Task.sleep(for: .seconds(30)) }; return nil })
        let seen = Calls(), task = Task { try await m.install(r, progress: { seen.add([$0.text]) }, ask: { _ in .yes }) }
        for _ in 0..<600 where !seen.all.contains(["Checking the app…"]) { try await Task.sleep(for: .milliseconds(50)) }
        task.cancel()
        let e = await stopped { _ = try await task.value }
        XCTAssertEqual(e, .cancelled); assertTidy()
    }

    func testAFullDiskIsSaidBeforeAnythingIsCopied() async throws {
        let m = installer(), r = request(try await zip(makeApp())); m.freeSpace = { _ in 5 }
        guard case .failed(let why) = await stopped({ try await install(m, r) }) else { return XCTFail() }
        XCTAssertTrue(why.contains("enough free space")); assertTidy()
    }

    func testTwoInstallsAtOnceKeepTheirOwnSettings() async throws {
        let m = installer(), z = try await zip(makeApp(named: "Other", id: "test.other"), as: "o.zip")
        var other = request(z); other.key = "github:fake/other"; other.repo = "other"; other.tag = "v9"
        let first = request(try await zip(makeApp())), second = other
        async let a = m.install(first, progress: { _ in }, ask: { _ in .yes }); async let b = m.install(second, progress: { _ in }, ask: { _ in .yes })
        let (x, y) = try await (a, b)
        XCTAssertEqual(x.record?.version, "v1.0"); XCTAssertEqual(y.record?.version, "v9"); XCTAssertEqual(try fm.contentsOfDirectory(atPath: applications.path).sorted(), ["Other.app", "Pixel.app"])
        let all = await store.all(); XCTAssertEqual(all.count, 2)
    }

    // MARK: only downloading

    func testDownloadOnlyChecksAndNeverOverwrites() async throws {
        var settings = InstallerSettings(); settings.downloadsFolder = at("Mine")
        let m = installer(settings), z = try await zip(makeApp()), sha = try FileHash.sha256(of: z)
        let one = try await m.download(request(z, digest: "sha256:" + sha), progress: { _ in }), two = try await m.download(request(z), progress: { _ in })
        XCTAssertEqual(one.file.lastPathComponent, "Pixel-mac.zip"); XCTAssertEqual(one.verified, true); XCTAssertEqual(two.file.lastPathComponent, "Pixel-mac 2.zip"); XCTAssertNil(two.verified)
        XCTAssertNotNil(try one.file.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties, "marked as a download, like a browser does")
        let bad = request(z, digest: "sha256:" + String(repeating: "0", count: 64))
        guard case .blocked = await stopped({ _ = try await m.download(bad, progress: { _ in }) }) else { return XCTFail() }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: at("Mine").path).filter { !$0.hasPrefix(".") }.count, 2)
    }

    func testOnlyHttpsIsDownloaded() async throws {
        let d = HTTPSDownloader()
        do { try await d.download(URL(string: "http://example.test/a.dmg")!, to: root.appendingPathComponent("a.dmg"), expectedSize: 1) { _ in }; XCTFail() }
        catch { XCTAssertTrue((error as? DownloadError)?.message.contains("https") == true) }
        do { _ = try await d.text(URL(string: "ftp://example.test/x")!, maxBytes: 10); XCTFail() } catch {}
    }

    func testHashingAFile() throws {
        let f = root.appendingPathComponent("x"); try Data("hello".utf8).write(to: f)
        XCTAssertEqual(try FileHash.sha256(of: f), "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
    }
}
