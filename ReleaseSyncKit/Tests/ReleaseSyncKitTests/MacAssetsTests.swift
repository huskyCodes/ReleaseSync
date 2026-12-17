import XCTest
@testable import ReleaseSyncKit

final class MacAssetsTests: XCTestCase {
    func assets(_ names: String...) -> [AssetInfo] { names.map { AssetInfo(name: $0, url: "https://example.test/" + $0) } }

    func testAppleSiliconPrefersItsOwnBuildThenUniversal() {
        let list = assets("App-1.0-x64.dmg", "App-1.0-arm64.dmg", "App-1.0-universal.dmg", "App-1.0-setup.exe", "App-1.0.AppImage", "App-1.0.tar.gz")
        XCTAssertEqual(MacAssets.pick(list, arch: .arm64)?.name, "App-1.0-arm64.dmg")
        XCTAssertEqual(MacAssets.pick(list, arch: .x64)?.name, "App-1.0-x64.dmg")
        XCTAssertEqual(MacAssets.choices(list, arch: .arm64).map(\.name), ["App-1.0-arm64.dmg", "App-1.0-universal.dmg", "App-1.0-x64.dmg"])
    }

    func testUniversalBeatsAnUnlabelledFile() {
        XCTAssertEqual(MacAssets.pick(assets("App.dmg", "App-universal.dmg"), arch: .arm64)?.name, "App-universal.dmg")
    }

    func testAnArm64OnlyBuildIsNeverOfferedOnIntel() {
        XCTAssertNil(MacAssets.pick(assets("App-arm64.dmg"), arch: .x64))
        XCTAssertEqual(MacAssets.pick(assets("App-x64.dmg"), arch: .arm64)?.name, "App-x64.dmg", "Intel builds run on Apple silicon")
    }

    func testDiskImagesBeatInstallersBeatZips() {
        XCTAssertEqual(MacAssets.pick(assets("App-macos.zip", "App-macos.pkg", "App-macos.dmg"))?.name, "App-macos.dmg")
        XCTAssertEqual(MacAssets.pick(assets("App-macos.zip", "App-macos.pkg"))?.name, "App-macos.pkg")
    }

    func testOtherSystemsSourceAndChecksumsAreLeftOut() {
        let list = assets("App-linux-x64.zip", "App-windows-x64.zip", "App-win64.zip", "App-1.0-src.zip", "App-source.zip", "App.dmg.sha256", "App.dmg.sig", "App-debug-symbols.zip", "App.AppImage", "App.deb")
        XCTAssertTrue(MacAssets.choices(list).isEmpty)
        XCTAssertNil(MacAssets.pick(list), "nothing here installs on a Mac")
        XCTAssertFalse(MacAssets.looksLikeMac(list))
    }

    func testAPlainZipNeedsMacInItsNameToCount() {
        XCTAssertFalse(MacAssets.looksLikeMac(assets("App-1.0.zip")))
        XCTAssertTrue(MacAssets.looksLikeMac(assets("App-1.0-macos.zip")))
        XCTAssertTrue(MacAssets.looksLikeMac(assets("App-1.0-osx-arm64.zip"), arch: .arm64))
        XCTAssertTrue(MacAssets.looksLikeMac(assets("Setup.dmg")))
        XCTAssertTrue(MacAssets.looksLikeMac(assets("App.pkg")))
        XCTAssertFalse(MacAssets.looksLikeMac(assets("App-arm64.dmg"), arch: .x64))
        XCTAssertFalse(MacAssets.looksLikeMac(nil))
        XCTAssertNil(MacAssets.pick(assets("Library.xcframework.zip")), "for programmers, not an app")
    }

    func testAFileStillUploadingIsSkipped() {
        var a = AssetInfo(name: "App.dmg", url: "x"); a.state = "uploading"
        XCTAssertNil(MacAssets.pick([a]))
    }

    func testASavedPatternWinsWhenItMatches() {
        let list = assets("App-1.0-arm64.dmg", "App-1.0-arm64.pkg", "App-1.0-universal.zip")
        XCTAssertEqual(MacAssets.pick(list, pattern: #"\.pkg$"#, arch: .arm64)?.name, "App-1.0-arm64.pkg")
        XCTAssertEqual(MacAssets.pick(list, pattern: "UNIVERSAL", arch: .arm64)?.name, "App-1.0-universal.zip", "ignores case")
        XCTAssertEqual(MacAssets.pick(list, pattern: "nothing matches this", arch: .arm64)?.name, "App-1.0-arm64.dmg", "falls back to the best one")
        XCTAssertEqual(MacAssets.pick(list, pattern: "([", arch: .arm64)?.name, "App-1.0-arm64.dmg", "a broken pattern is ignored")
    }

    func testKinds() {
        XCTAssertEqual(MacAssets.kind(of: "A.DMG"), .dmg); XCTAssertEqual(MacAssets.kind(of: "a.pkg"), .pkg); XCTAssertEqual(MacAssets.kind(of: "a.zip"), .zip); XCTAssertEqual(MacAssets.kind(of: "a.exe"), .unknown)
    }

    func testCompressedTarFilesCountOnlyWhenTheySayTheyHoldAMacApp() {
        XCTAssertEqual(MacAssets.kind(of: "Foo.app.tar.gz"), .tar); XCTAssertEqual(MacAssets.kind(of: "Foo.TXZ"), .tar); XCTAssertEqual(MacAssets.kind(of: "Foo.app.zip"), .zip)
        XCTAssertEqual(MacAssets.pick(assets("Foo_aarch64.app.tar.gz", "foo-linux-x64.tar.gz"), arch: .arm64)?.name, "Foo_aarch64.app.tar.gz")
        XCTAssertNil(MacAssets.pick(assets("foo-1.0.tar.gz", "foo-aarch64-apple-darwin.tar.gz", "foo-darwin-arm64.tar.xz"), arch: .arm64), "source code and command-line tools")
        XCTAssertEqual(MacAssets.pick(assets("Foo-macos.tar.gz", "Foo-macos.zip", "Foo-macos.dmg"), arch: .arm64)?.name, "Foo-macos.dmg")
        XCTAssertTrue(MacAssets.looksLikeMac(assets("Foo.app.zip"))); XCTAssertTrue(MacAssets.looksLikeMac(assets("Foo-macos.tar.xz")))
    }

    func testTheBuildForThisMacOSIsChosen() {
        func best(_ names: [String], system: Int) -> String? { names.compactMap { n in MacAssets.score(AssetInfo(name: n, url: "x"), arch: .arm64, system: system).map { (n, $0) } }.max { $0.1 < $1.1 }?.0 }
        let list = ["App-macOS11.dmg", "App-macOS14.dmg", "App-macOS26.dmg"]
        XCTAssertEqual(best(list, system: 15), "App-macOS14.dmg"); XCTAssertEqual(best(list, system: 26), "App-macOS26.dmg"); XCTAssertEqual(best(list, system: 12), "App-macOS11.dmg")
        XCTAssertEqual(best(["App-sonoma.zip", "App-ventura.zip"], system: 13), "App-ventura.zip")
        XCTAssertEqual(MacAssets.systemNamed(in: "Tool-mac-arm64.dmg"), nil); XCTAssertEqual(MacAssets.systemNamed(in: "Tool_macos_13.5_x64.dmg"), 13)
    }
}
