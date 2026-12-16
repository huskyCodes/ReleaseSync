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
        // the window around the pages
        ("shell-collapsed", { $0.prefs.sidebarCollapsed = true }),
        ("shell-small", { _ in }),
        ("shell-small-settings", { $0.nav.showSettings(.installation) }),
        ("shell-150", { $0.prefs.interfaceScale = 1.5 }),
        ("shell-80", { $0.prefs.interfaceScale = 0.8 }),
        ("shell-compact", { $0.prefs.density = .compact; $0.prefs.accentHex = "#3DC48C" }),
        ("shell-light", { $0.prefs.appearance = .light; $0.prefs.accentHex = "#F59E42"; $0.nav.showSettings(.appearance) }),
        ("shell-selfupdate", { $0.scheduler.selfUpdate.show(.init(version: "9.9", page: SelfUpdate.projectPage)); $0.nav.showSettings(.updates) }),
        ("settings-general", { $0.nav.showSettings(.general) }),
        ("settings-github", { $0.nav.showSettings(.github) }),
        ("settings-updates", { $0.nav.showSettings(.updates) }),
        ("settings-installation", { $0.nav.showSettings(.installation) }),
        ("settings-security", { $0.prefs.useVirusTotal = true; $0.nav.showSettings(.security) }),
        ("settings-appearance", { $0.nav.showSettings(.appearance) }),
        ("settings-data", { $0.nav.showSettings(.data) }),
        ("settings-data-sync", { $0.prefs.syncMode = .gist; $0.nav.showSettings(.data) }),
    ]
    /// Windows that aren't the usual size: the smallest one, the smallest at the biggest interface size, and long pages.
    private static let sizes: [String: NSSize] = [
        "shell-small": NSSize(width: 820, height: 520), "shell-small-settings": NSSize(width: 820, height: 520), "shell-150": NSSize(width: 1230, height: 780),
        "settings-data": NSSize(width: 1280, height: 1700), "settings-data-sync": NSSize(width: 1280, height: 2200), "settings-github": NSSize(width: 1280, height: 1000),
    ]

    func testPhotographEveryScreen() async throws {
        guard let folder = ProcessInfo.processInfo.environment["RELEASESYNC_SHOTS"] else { throw XCTSkip("set RELEASESYNC_SHOTS to a folder") }
        let only = ProcessInfo.processInfo.environment["RELEASESYNC_SHOTS_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        for shot in Self.shots where only?.contains(shot.name) ?? true {
            let models = AppModels.demo()
            shot.setUp(models)
            try await Self.photograph(ScaledRoot(), models: models, size: Self.sizes[shot.name] ?? NSSize(width: 1280, height: 860), to: URL(fileURLWithPath: folder).appendingPathComponent(shot.name + ".png"))
        }
    }

    /// The menu bar icon, much enlarged, on a light and a dark bar; and the app with nothing in it yet.
    func testPhotographTheSmallThings() async throws {
        guard let folder = ProcessInfo.processInfo.environment["RELEASESYNC_SHOTS"] else { throw XCTSkip("set RELEASESYNC_SHOTS to a folder") }
        let icon = Image(nsImage: MenuBarItem.icon).renderingMode(.template)
        let bars = HStack(spacing: 0) {
            ForEach([true, false], id: \.self) { dark in
                HStack(spacing: 40) { icon; icon.resizable().frame(width: 144, height: 144) }.frame(width: 300, height: 200).foregroundStyle(dark ? .white : .black).background(dark ? .black : .white)
            }
        }
        try await Self.photograph(bars, models: .blank(), size: NSSize(width: 600, height: 200), to: URL(fileURLWithPath: folder).appendingPathComponent("menubar-icon.png"))
        let empty = AppModels.blank()
        empty.library.load()
        try await Self.photograph(ScaledRoot(), models: empty, size: NSSize(width: 1280, height: 860), to: URL(fileURLWithPath: folder).appendingPathComponent("shell-empty.png"))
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
