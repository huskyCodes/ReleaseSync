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
        ("activity", { $0.nav.page = .activity }),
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
