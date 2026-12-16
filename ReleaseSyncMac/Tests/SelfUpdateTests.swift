import ReleaseSyncKit
import XCTest
@testable import ReleaseSync

@MainActor
final class SelfUpdateTests: XCTestCase {
    private func release(_ tag: String, _ files: [String], prerelease: Bool = false) -> [String: Any] {
        ["tag_name": tag, "name": tag, "body": "", "prerelease": prerelease, "draft": false, "published_at": "2026-01-01T00:00:00Z", "html_url": "https://evil.example/\(tag)",
         "assets": files.map { ["name": $0, "browser_download_url": "https://github.com/x/y/\($0)", "size": 10, "content_type": "application/octet-stream", "download_count": 1] as [String: Any] }]
    }

    private func check(_ releases: [[String: Any]], current: String = "0.1.0") async throws -> SelfUpdate {
        let data = try JSONSerialization.data(withJSONObject: releases)
        let s = SelfUpdate(client: SourceClient(send: { r in
            XCTAssertEqual(r.url?.path, "/repos/huskyCodes/ReleaseSync/releases")
            return HTTPReply(status: 200, headers: [:], body: data)
        }), current: current)
        s.latestTag = { nil }
        await s.check(manual: true)
        return s
    }

    func testNothingIsSaidWithoutAFileForTheMac() async throws {
        let s = try await check([release("v1.13.0", ["ReleaseSync-Setup.exe", "ReleaseSync-win-x64.zip"])])
        XCTAssertNil(s.offer); XCTAssertEqual(s.status, "You're on the latest version (0.1.0).")
    }

    func testANewerMacFileIsOfferedWithItsReleasePage() async throws {
        let s = try await check([release("v1.14.0", ["ReleaseSync-Setup.exe", "ReleaseSync-0.2.0-macos.dmg"]), release("v1.13.0", ["ReleaseSync-Setup.exe"])])
        XCTAssertEqual(s.offer?.version, "0.2.0", "the Mac file's own number, not the Windows one")
        XCTAssertEqual(s.offer?.page.absoluteString, "https://github.com/huskyCodes/ReleaseSync/releases/tag/v1.14.0", "never an address from the answer")
    }

    func testAMacFileWithoutAVersionIsNotOffered() async throws {
        let s = try await check([release("v1.14.0", ["ReleaseSync-Setup.exe", "ReleaseSync.dmg"])])
        XCTAssertNil(s.offer, "the tag is the Windows app's number, so it says nothing about the Mac app")
    }

    func testTheSameVersionAndPreReleasesAreNotOffered() async throws {
        var s = try await check([release("v1.14.0", ["ReleaseSync-0.1.0-macos.dmg"])]); XCTAssertNil(s.offer)
        s = try await check([release("v2.0", ["ReleaseSync-2.0-macos.dmg"], prerelease: true)]); XCTAssertNil(s.offer)
    }

    func testTheReleasesAreOnlyReadAgainWhenThereIsANewOne() async throws {
        final class Count: @unchecked Sendable { var n = 0 }
        let count = Count(), data = try JSONSerialization.data(withJSONObject: [release("v1", ["a.exe"])])
        let s = SelfUpdate(client: SourceClient(send: { _ in count.n += 1; return HTTPReply(status: 200, headers: [:], body: data) }), current: "0.1.0")
        s.latestTag = { "v1" }
        await s.check(manual: false); await s.check(manual: false)
        XCTAssertEqual(count.n, 1)
        s.latestTag = { "v2" }
        await s.check(manual: false)
        XCTAssertEqual(count.n, 2)
    }
}
