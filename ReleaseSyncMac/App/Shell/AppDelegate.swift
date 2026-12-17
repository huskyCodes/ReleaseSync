import AppKit
import Observation
import ReleaseSyncKit

/// The life of the app around its pages: the one window, the menu bar item, notifications, and staying open when the window is closed.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let models: AppModels
    let notifier = Notifier()
    private(set) var window: MainWindow?
    private var menuBar: MenuBarItem?
    /// Links that came in while the app was still starting.
    private var earlyLinks: [URL] = [], started = false
    /// Quits the app (tests stand in for it).
    var quit: () -> Void = { NSApp.terminate(nil) }
    /// Puts the window in front (tests leave it off the screen).
    var present: (NSWindow) -> Void = { window in NSApp.activate(); window.deminiaturize(nil); window.makeKeyAndOrderFront(nil) }

    override convenience init() { self.init(models: Self.launchModels()) }
    init(models: AppModels) { self.models = models; super.init() }

    private static func launchModels() -> AppModels {
        // under tests the app is only a host: it must not read the real library or Keychain (macOS may ask permission and wait for an answer)
        if isTesting { return .blank() }
        #if DEBUG
        // `--demo` shows a made-up library, so the app can be tried and photographed without touching anything
        if CommandLine.arguments.contains("--demo") { return .demo() }
        #endif
        return .live()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !isTesting else { return }
        NSWindow.allowsAutomaticWindowTabbing = false
        let hidden = models.prefs.startInBackground && LoginItem.openedAtLogin()
        connect()
        models.nav.page = models.prefs.startPage
        #if DEBUG
        if CommandLine.arguments.contains("--drawer") { models.nav.drawerApp = models.library.apps.first }
        if let i = CommandLine.arguments.firstIndex(of: "--page"), i + 1 < CommandLine.arguments.count, let page = Page(rawValue: CommandLine.arguments[i + 1]) { models.nav.page = page }
        #endif
        if !hidden { showWindow() }
        Task { await start() }
        #if DEBUG
        Task { await WindowSnapshot.takeIfAsked() }
        #endif
    }

    /// Opens the library, then syncs, checks and backs up as the settings say. This doesn't wait for the window: at login there may be none.
    private func start() async {
        models.library.load()
        if let note = models.library.store.repairNote { models.toasts.show(note, .warn); models.activity.add(note, .warn) }
        await models.library.loadCachedReleases()
        await models.install.load(releases: models.library.releases)
        started = true
        earlyLinks.forEach(follow); earlyLinks = []
        await models.scheduler.begin()
    }

    /// Ties the parts together and keeps them in step with the settings.
    private func connect() {
        notifier.act = { [weak self] kind, updateAll in self?.notificationClicked(kind, updateAll: updateAll) }
        notifier.connect()
        models.scheduler.notify = { [notifier] in await notifier.post($0) }
        let menuBar = MenuBarItem(models: models, actions: .init(
            open: { [weak self] in self?.showWindow() },
            check: { [models] in Task { await models.scheduler.checkNow() } },
            stopChecking: { [models] in Task { await models.library.cancelCheck() } },
            updateAll: { [weak self] in self?.notificationClicked(.updates, updateAll: true) },
            settings: { [weak self] in self?.models.nav.show(.settings); self?.showWindow() }))
        self.menuBar = menuBar
        watch({ [models] in MenuBarState(shown: models.prefs.showMenuBar, updates: models.scheduler.waiting.count) }) { menuBar.show($0.shown, updates: $0.updates) }
        // an install may have something to ask while the window is closed
        watch({ [models] in models.install.question?.id }) { [weak self] in if $0 != nil { self?.showWindow() } }
        followAppearance()
    }

    private struct MenuBarState { let shown: Bool; let updates: Int }

    /// Light or dark for everything the app shows, also its menus, alerts and folder pickers.
    private func followAppearance() {
        watch({ [models] in models.prefs.appearance }) { look in
            NSApp.appearance = look == .system ? nil : NSAppearance(named: look == .dark ? .darkAqua : .aqua)
        }
    }

    func notificationClicked(_ kind: UpdateScheduler.Notice.Kind, updateAll: Bool) {
        if kind == .selfUpdate { models.scheduler.selfUpdate.openPage(); return }
        models.nav.show(.updates)
        showWindow()
        if updateAll { Task { [models] in await models.scheduler.updateAll() } }
    }

    // MARK: links

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { if started { follow(url) } else { earlyLinks.append(url) } }
    }

    /// Follows a `releasesync://` link. Any web page can hold one, so a link only ever shows something: it never adds, installs or updates by itself.
    func follow(_ url: URL) {
        guard url.scheme?.lowercased() == "releasesync" else { return }
        showWindow()
        switch url.host()?.lowercased() {
        case "add":
            let repo = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name.lowercased() == "repo" }?.value ?? ""
            guard repo.count < 500, RepoRef.parse(repo) != nil else { models.toasts.show("That link doesn't name a project ReleaseSync knows.", .warn); return }
            Task { [models] in await models.add.open(repo) }
        case "updates", "update-all": models.nav.show(.updates)
        default: break
        }
    }

    // MARK: the window

    /// Brings the window forward, making it the first time.
    func showWindow() {
        let first = window == nil
        if first {
            let made = MainWindow(models: models, notifier: notifier)
            made.delegate = self
            if !isTesting { made.rememberPlace() }
            window = made
            watch({ [models] in models.prefs.interfaceScale }) { [weak made] in made?.setScale($0) }
        }
        present(window!)
        // closing the window only hides it, so this may be the first look in hours
        if !first, Date().timeIntervalSince(models.scheduler.selfUpdate.lastAsk) > 900 { Task { [models] in await models.scheduler.checkSelf() } }
    }

    func windowWillClose(_ notification: Notification) {
        if !models.prefs.keepRunning { DispatchQueue.main.async { [quit] in quit() } }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// The Dock icon was clicked, or the app was opened again while it runs.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showWindow()
        return false
    }
}

/// Calls `act` with what `read` gives, now and each time something it looked at changes.
@MainActor
func watch<T>(_ read: @escaping @MainActor () -> T, _ act: @escaping @MainActor (T) -> Void) {
    act(withObservationTracking(read) { Task { @MainActor in watch(read, act) } })
}
