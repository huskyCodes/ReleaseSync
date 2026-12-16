import AppKit
import SwiftUI
import XCTest
@testable import ReleaseSync

/// Pictures of every screen with made-up data, to look at the layout without opening the app. Off unless asked for:
/// `TEST_RUNNER_RELEASESYNC_SHOTS=/some/folder xcodebuild … test -only-testing:ReleaseSyncTests/ScreenshotTests`
/// (add `TEST_RUNNER_RELEASESYNC_SHOTS_ONLY=library,settings` for a few of them). Nothing is put on screen.
@MainActor
final class ScreenshotTests: XCTestCase {
    /// Name, how the app is set up for it. Add a line here for each new screen or state.
    private static let shots: [(name: String, setUp: (AppModels) -> Void)] = [
        ("library", { $0.nav.page = .library }),
        ("library-list", { $0.nav.page = .library; $0.prefs.viewMode = .list }),
        ("library-light", { $0.nav.page = .library; $0.prefs.appearance = .light }),
        ("updates", { $0.nav.page = .updates }),
        ("discover", { $0.nav.page = .discover }),
        ("trylater", { $0.nav.page = .tryLater }),
        ("scan", { $0.nav.page = .scan }),
        ("import", { $0.nav.page = .importExport }),
        ("scan-light", { $0.nav.page = .scan; $0.prefs.appearance = .light; $0.prefs.scanFolders = ["/Volumes/Demo/Portable apps"] }),
        ("import-found", { $0.nav.page = .importExport; $0.importer.text = "https://github.com/example-org/pixel-player\nhttps://gitlab.com/demo/group/tool\n" + (1...11).map { "fake-labs/example-\($0)" }.joined(separator: "\n"); $0.importer.installAfter = true }),
        ("activity", { $0.nav.page = .activity }),
        ("activity-days", { $0.nav.page = .activity; $0.prefs.appearance = .light; $0.activity.add("Checked 11 apps", at: Date(timeIntervalSinceNow: -90_000)); $0.activity.add("Couldn't reach git.example.test", .warn, at: Date(timeIntervalSinceNow: -300_000)) }),
        ("activity-empty", { $0.nav.page = .activity; $0.activity.clear() }),
        ("settings", { $0.nav.page = .settings }),
        ("drawer", { $0.nav.drawerApp = $0.library.apps.first }),
    ]

    func testPhotographEveryScreen() async throws {
        guard let folder = ProcessInfo.processInfo.environment["RELEASESYNC_SHOTS"] else { throw XCTSkip("set RELEASESYNC_SHOTS to a folder") }
        let only = ProcessInfo.processInfo.environment["RELEASESYNC_SHOTS_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        for shot in Self.shots where only?.contains(shot.name) ?? true {
            let models = AppModels.demo()
            shot.setUp(models)
            try await Self.photograph(RootView(), models: models, size: NSSize(width: 1280, height: 860), to: URL(fileURLWithPath: folder).appendingPathComponent(shot.name + ".png"))
        }
    }

    /// The Scan and Import pages at the smallest window size and in full length, and the window for linking by hand.
    func testPhotographScanAndImportParts() async throws {
        guard let folder = ProcessInfo.processInfo.environment["RELEASESYNC_SHOTS"] else { throw XCTSkip("set RELEASESYNC_SHOTS to a folder") }
        func shot<V: View>(_ name: String, _ view: V, _ w: CGFloat, _ h: CGFloat, _ models: AppModels? = nil) async throws {
            try await Self.photograph(view.background(Theme.bg), models: models ?? .demo(), size: NSSize(width: w, height: h), to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
        }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try await shot("part-scan-long", ScanPage(), 1030, 1480)
        try await shot("part-scan-narrow", ScanPage(), 568, 1500)
        try await shot("part-import-narrow", ImportExportPage(), 568, 1500)
        try await shot("part-import-wide", ImportExportPage(), 1028, 1000)
        let row = DemoLibrary.scan()[6], results = DemoLibrary.discover().map(\.repo)
        try await shot("part-link", LinkSheet(row: row), 520, 300)
        try await shot("part-link-results", LinkSheet(row: row, results: results), 520, 560)
        let fresh = AppModels.blank(); fresh.prefs.appearance = .dark
        try await shot("part-scan-first", ScanPage(), 1030, 500, fresh)
    }

    /// Draws a view in a window that is never shown, gives it a moment to settle, and saves what it looks like.
    static func photograph<V: View>(_ view: V, models: AppModels, size: NSSize, to url: URL) async throws {
        let light = models.prefs.appearance == .light
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        let host = NSHostingView(rootView: view.models(models).environment(\.colorScheme, light ? .light : .dark).frame(width: size.width, height: size.height))
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        for _ in 0..<6 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(120)) }
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
        window.close()
    }
}
