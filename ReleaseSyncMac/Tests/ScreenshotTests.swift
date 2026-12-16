import AppKit
import ReleaseSyncKit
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
        ("library-grouped-off", { $0.prefs.groupItems = false; $0.prefs.sort = "Status" }),
        ("library-hidden", { $0.actions.status = .hidden }),
        ("library-nothing", { $0.actions.query = "zzz" }),
        ("updates-light", { $0.nav.page = .updates; $0.prefs.appearance = .light }),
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
    /// Single parts, photographed on their own: windows, and things too tall for the app's window.
    private static let parts: [(name: String, size: NSSize, view: (AppModels) -> AnyView)] = [
        ("part-drawer-update", NSSize(width: 440, height: 2300), { drawer("pixel-player", $0) }),
        ("part-drawer-light", NSSize(width: 440, height: 2300), { $0.prefs.appearance = .light; return drawer("quick-notes", $0) }),
        ("part-drawer-none", NSSize(width: 440, height: 1900), { drawer("port-checker", $0) }),
        ("part-drawer-missing", NSSize(width: 440, height: 1900), { drawer("moved-away", $0) }),
        ("part-drawer-source", NSSize(width: 440, height: 2000), { drawer("code-only", $0) }),
        ("part-drawer-nomac", NSSize(width: 440, height: 1900), { drawer("retro-launcher", $0) }),
        ("part-library-narrow", NSSize(width: 568, height: 700), { _ in AnyView(LibraryPage().background(Theme.bg)) }),
        ("part-library-narrow-list", NSSize(width: 568, height: 700), { $0.prefs.viewMode = .list; return AnyView(LibraryPage().background(Theme.bg)) }),
        ("part-updates-narrow", NSSize(width: 568, height: 700), { _ in AnyView(UpdatesPage().background(Theme.bg)) }),
        ("part-busy", NSSize(width: 640, height: 260), { m in
            let app = m.library.apps[0], going = InstallProgress(fraction: 0.4, text: "Downloading 19 MB of 48 MB")
            return AnyView(VStack(spacing: 20) { AppProgressView(app: app, progress: going).frame(width: 300); AppProgressView(app: app, progress: InstallProgress(fraction: nil, text: "Checking…")).frame(width: 300)
                BackupList(backups: [.init(version: "v2.2.0", date: Date().addingTimeInterval(-400_000), url: URL(fileURLWithPath: "/tmp/a/b"))], restore: { _ in }, openFolder: { _ in }).frame(width: 392) }.padding().background(Theme.surface))
        }),
        ("part-prompt-remove", NSSize(width: 440, height: 260), { m in m.actions.askRemove(m.library.apps.first { $0.repo == "pixel-player" }!); return AnyView(PromptDialog(prompt: m.actions.prompt!, close: {})) }),
        ("part-prompt-group", NSSize(width: 440, height: 260), { m in m.actions.askNewGroup(); return AnyView(PromptDialog(prompt: m.actions.prompt!, close: {})) }),
        ("part-relink", NSSize(width: 520, height: 420), { m in
            m.actions.changeRepository(m.library.apps[0])
            var found = RepoInfo(); found.name = "pixel-player"; found.ownerLogin = "demo-labs"; found.fullName = "demo-labs/pixel-player"; found.stars = 8400; found.description = "A small, fast media player for video and audio, in its new home."
            m.actions.relinking!.choose(found)
            return AnyView(RelinkDialog(model: m.actions.relinking!, close: {}))
        }),
    ]

    private static func drawer(_ repo: String, _ m: AppModels) -> AnyView {
        AnyView(DetailDrawer(app: m.library.apps.first { $0.repo == repo }!, close: {}).background(Theme.surface))
    }

    /// The demo, with empty folders standing in for the installed apps so that what needs a real app (Open, for one) shows.
    private static func demoWithApps() throws -> AppModels {
        let m = AppModels.demo(), folder = FileManager.default.temporaryDirectory.appendingPathComponent("RSShots-" + UUID().uuidString, isDirectory: true)
        var records = DemoLibrary.installs()
        for key in records.keys {
            let app = folder.appendingPathComponent(String(key.split(separator: "/").last!) + ".app", isDirectory: true)
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            records[key]!.bundlePath = app.path; records[key]!.signer = "Example Developer"
        }
        return AppModels(prefs: m.prefs, library: m.library, install: InstallModel(showing: records, log: m.activity, toasts: m.toasts), discover: m.discover, scan: m.scan, lan: m.lan, toasts: m.toasts, activity: m.activity)
    }

    func testPhotographEveryScreen() async throws {
        guard let folder = ProcessInfo.processInfo.environment["RELEASESYNC_SHOTS"] else { throw XCTSkip("set RELEASESYNC_SHOTS to a folder") }
        let only = ProcessInfo.processInfo.environment["RELEASESYNC_SHOTS_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        for shot in Self.shots where only?.contains(shot.name) ?? true {
            let models = try Self.demoWithApps()
            shot.setUp(models)
            try await Self.photograph(ScaledRoot(), models: models, size: Self.sizes[shot.name] ?? NSSize(width: 1280, height: 860), to: URL(fileURLWithPath: folder).appendingPathComponent(shot.name + ".png"))
        }
        for part in Self.parts where only?.contains(part.name) ?? true {
            let models = try Self.demoWithApps()
            try await Self.photograph(part.view(models), models: models, size: part.size, to: URL(fileURLWithPath: folder).appendingPathComponent(part.name + ".png"))
        }
        if only?.contains("library-empty") ?? true { try await Self.photograph(RootView(), models: AppModels.blank(), size: NSSize(width: 1280, height: 860), to: URL(fileURLWithPath: folder).appendingPathComponent("library-empty.png")) }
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
