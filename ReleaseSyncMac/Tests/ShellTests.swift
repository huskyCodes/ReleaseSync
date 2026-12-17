import AppKit
import ReleaseSyncKit
import ServiceManagement
import SwiftUI
import XCTest
@testable import ReleaseSync

/// The window and what is around it: closing and coming back, its size, the menu bar menu, the app's menus, start at login and the look.
/// No window is put on screen and nothing is asked of macOS.
@MainActor
final class ShellTests: XCTestCase {
    private func delegate() -> (AppDelegate, shown: () -> [NSWindow], quits: () -> Int) {
        final class Seen { var windows: [NSWindow] = []; var quits = 0 }
        let seen = Seen(), d = AppDelegate(models: .blank())
        d.present = { seen.windows.append($0) }
        d.quit = { seen.quits += 1 }
        return (d, { seen.windows }, { seen.quits })
    }

    private func settle(_ ms: Int = 60) async throws { try await Task.sleep(for: .milliseconds(ms)) }

    // MARK: links

    func testLinksOnlyEverShowSomething() async throws {
        let (d, shown, _) = delegate()
        d.follow(URL(string: "https://e.test/add?repo=fake/cool")!)
        XCTAssertTrue(shown().isEmpty, "only its own kind of link")
        d.follow(URL(string: "releasesync://update-all")!)
        XCTAssertEqual(shown().count, 1); XCTAssertEqual(d.models.nav.page, .updates); XCTAssertFalse(d.models.scheduler.isUpdatingAll, "a web page can't start an update")
        d.follow(URL(string: "releasesync://add?repo=nonsense")!)
        XCTAssertFalse(d.models.add.isOpen); XCTAssertTrue(d.models.toasts.items.last?.message.contains("doesn't name a project") == true)
        d.follow(URL(string: "releasesync://add?repo=fake/cool")!)
        for _ in 0..<100 where !d.models.add.isOpen { try await settle(10) }
        XCTAssertTrue(d.models.add.isOpen); XCTAssertTrue(d.models.library.apps.isEmpty, "adding stays the person's choice")
    }

    func testTheSidebarButtonAndTheMenuAgreeInASmallWindow() {
        let m = AppModels.blank()
        m.nav.smallWindow = true; m.nav.toggleSidebar(m.prefs)
        XCTAssertTrue(m.nav.openedWhileSmall); XCTAssertFalse(m.prefs.sidebarCollapsed, "the choice for a wide window stays")
        m.nav.smallWindow = false; XCTAssertFalse(m.nav.openedWhileSmall)
        m.nav.toggleSidebar(m.prefs); XCTAssertTrue(m.prefs.sidebarCollapsed)
    }

    // MARK: the window

    func testThereIsOnlyEverOneWindow() {
        let (d, shown, _) = delegate()
        d.showWindow(); d.showWindow()
        XCTAssertFalse(d.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false), "macOS must not make a window of its own")
        XCTAssertEqual(shown().count, 3); XCTAssertEqual(Set(shown().map(ObjectIdentifier.init)).count, 1)
        XCTAssertFalse(d.window!.isReleasedWhenClosed)
    }

    func testClosingTheWindowKeepsRunningOnlyWhenAskedTo() async throws {
        let (d, shown, quits) = delegate()
        d.showWindow()
        XCTAssertTrue(d.window!.delegate === d)
        // (a window that was never shown doesn't report that it closes, so the delegate is told here)
        func close() async throws { d.window!.close(); d.windowWillClose(Notification(name: NSWindow.willCloseNotification)); try await settle() }
        try await close()
        XCTAssertEqual(quits(), 0); XCTAssertFalse(d.applicationShouldTerminateAfterLastWindowClosed(NSApp))
        d.showWindow()
        XCTAssertEqual(Set(shown().map(ObjectIdentifier.init)).count, 1, "the same window comes back")
        d.models.prefs.keepRunning = false
        try await close()
        XCTAssertEqual(quits(), 1)
    }

    func testTheSmallestWindowGrowsWithTheInterfaceSize() async throws {
        let (d, _, _) = delegate()
        d.showWindow()
        let w = d.window!
        w.setScale(1, room: NSSize(width: 3000, height: 2000))      // whatever screen the tests run on
        XCTAssertEqual(w.contentMinSize, MainWindow.smallest)
        w.setContentSize(MainWindow.smallest)
        w.setScale(1.5, room: NSSize(width: 3000, height: 2000))
        XCTAssertEqual(w.contentMinSize, NSSize(width: 1230, height: 780))
        XCTAssertEqual(w.contentView!.frame.width, 1230, accuracy: 1); XCTAssertEqual(w.contentView!.frame.height, 780, accuracy: 1)
        XCTAssertEqual(w.backingScaleFactor, NSWindow().backingScaleFactor * 1.5, accuracy: 0.01, "text stays sharp")
        w.setScale(1.5, room: NSSize(width: 1000, height: 700))
        XCTAssertLessThanOrEqual(w.contentMinSize.width, 1000, "never bigger than the screen")
        d.models.prefs.interfaceScale = 0.8; try await settle()
        XCTAssertEqual(w.contentMinSize.width, 656, accuracy: 1, "a change in Settings reaches the open window")
    }

    func testClickingANotificationOpensUpdates() {
        let (d, shown, _) = delegate()
        d.notificationClicked(.updates, updateAll: false)
        XCTAssertEqual(d.models.nav.page, .updates); XCTAssertEqual(shown().count, 1)
    }

    // MARK: menus

    func testTheMenuBarMenuSaysHowThingsAre() {
        var pressed: [String] = []
        let actions = MenuBarItem.Actions(open: { pressed.append("open") }, check: { pressed.append("check") }, stopChecking: {}, updateAll: { pressed.append("all") }, settings: { pressed.append("settings") })
        let quiet = MenuBarItem(models: .blank(), actions: actions).makeItems().map(\.title)
        XCTAssertEqual(quiet.filter { !$0.isEmpty }, ["Open ReleaseSync", "No updates waiting", "Not checked yet", "Check for updates", "Settings…", "Quit ReleaseSync"])
        let demo = AppModels.demo(), item = MenuBarItem(models: demo, actions: actions), items = item.makeItems(), n = demo.scheduler.waiting.count
        XCTAssertGreaterThan(n, 0)
        for title in ["Open ReleaseSync", "Check for updates", "Update all (\(n))", "Settings…"] {
            guard let i = items.first(where: { $0.title == title }), let action = i.action else { XCTFail(title); continue }
            XCTAssertTrue(i.isEnabled); _ = (i.target as? NSObject)?.perform(action, with: i)
        }
        withExtendedLifetime(item) {}
        XCTAssertEqual(pressed, ["open", "check", "all", "settings"])
        XCTAssertTrue(MenuBarItem.icon.isTemplate)
    }

    /// The menus SwiftUI made for the app that hosts these tests are the real ones.
    func testTheAppsMenusHaveTheirShortcuts() throws {
        var found: [String: String] = [:]
        func walk(_ menu: NSMenu) {
            menu.delegate?.menuNeedsUpdate?(menu); menu.update()
            for i in menu.items { if !i.keyEquivalent.isEmpty { found[i.title] = i.keyEquivalent }; if let s = i.submenu { walk(s) } }
        }
        walk(try XCTUnwrap(NSApp.mainMenu))
        XCTAssertEqual(found["Settings…"], ","); XCTAssertEqual(found["Check for Updates"], "r"); XCTAssertEqual(found["Find or Add…"], "f")
        for (i, page) in Page.primary.enumerated() { XCTAssertEqual(found[page.title], String(i + 1)) }
        for wanted in ["Close", "Copy", "Paste", "Undo", "Select All", "Quit ReleaseSync", "Actual Size"] { XCTAssertNotNil(found[wanted], "\(wanted) in \(found.keys.sorted())") }
    }

    // MARK: start at login

    func testStartAtLoginShowsWhatMacOSSays() async {
        final class Fake: @unchecked Sendable { var status = SMAppService.Status.notRegistered; var fails = false }
        struct No: LocalizedError { var errorDescription: String? { "Not allowed" } }
        let mac = Fake()
        let login = LoginItem(service: .init(status: { mac.status }, register: { if mac.fails { throw No() }; mac.status = .enabled }, unregister: { mac.status = .notRegistered }))
        await login.refresh(); XCTAssertEqual(login.state, .off)
        await login.set(true); XCTAssertEqual(login.state, .on); XCTAssertNil(login.problem)
        mac.status = .requiresApproval
        await login.refresh(); XCTAssertEqual(login.state, .needsApproval)
        await login.set(false); XCTAssertEqual(login.state, .off)
        mac.fails = true
        await login.set(true); XCTAssertEqual(login.state, .off); XCTAssertEqual(login.problem, "macOS wouldn't change that: Not allowed")
    }

    func testOpeningAtLoginIsToldApartFromOpeningByHand() {
        let byHand = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication), targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        XCTAssertFalse(LoginItem.openedAtLogin(byHand)); XCTAssertFalse(LoginItem.openedAtLogin(nil))
        byHand.setParam(NSAppleEventDescriptor(enumCode: OSType(keyAELaunchedAsLogInItem)), forKeyword: AEKeyword(keyAEPropData))
        XCTAssertTrue(LoginItem.openedAtLogin(byHand))
    }

    // MARK: the look

    func testAccentAndDensityTakeEffectAtOnce() {
        let prefs = ViewPrefs(defaults: UserDefaults(suiteName: "ReleaseSyncTests-" + UUID().uuidString)!)
        defer { _ = ViewPrefs(defaults: UserDefaults(suiteName: "ReleaseSyncTests-" + UUID().uuidString)!) }
        let blue = NSColor(Theme.accent).usingColorSpace(.sRGB), roomy = Theme.pagePadding
        prefs.accentHex = "#3DC48C"; prefs.density = .compact
        XCTAssertNotEqual(NSColor(Theme.accent).usingColorSpace(.sRGB), blue); XCTAssertLessThan(Theme.pagePadding, roomy)
        prefs.reduceMotion = true
        XCTAssertNil(Theme.motion(.default))
        prefs.resetPreferences()
        XCTAssertEqual(NSColor(Theme.accent).usingColorSpace(.sRGB), blue); XCTAssertEqual(Theme.pagePadding, roomy); XCTAssertEqual(prefs.interfaceScale, 1)
    }

    func testSafetyCopiesStopAtOnceWhenTurnedOff() throws {
        let m = AppModels.blank()
        m.library.load()
        let doc = try XCTUnwrap(m.library.doc)
        m.prefs.keepSafetyCopies = false
        try m.library.store.save(doc); try m.library.store.save(doc)
        XCTAssertEqual(m.library.store.copies().count, 0)
        m.library.store.makeCopyNow(doc)
        XCTAssertEqual(m.library.store.copies().count, 1, "asked for by hand it is always made")
    }

    /// Buttons that are already on the page must change colour too, not only ones drawn later.
    func testAButtonOnThePageIsRedrawnInTheNewAccent() async throws {
        let prefs = ViewPrefs(defaults: UserDefaults(suiteName: "ReleaseSyncTests-" + UUID().uuidString)!)
        defer { prefs.resetPreferences() }
        let host = NSHostingView(rootView: Button("          ") {}.buttonStyle(PrimaryButtonStyle(height: 60)).frame(width: 200, height: 60))
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 200, height: 60), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        func middle() async throws -> NSColor {
            for _ in 0..<4 { host.layoutSubtreeIfNeeded(); try await settle() }
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds)); host.cacheDisplay(in: host.bounds, to: rep)
            return try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2))
        }
        let before = try await middle()
        prefs.accentHex = "#F2685B"
        let after = try await middle()
        XCTAssertGreaterThan(after.redComponent, before.redComponent + 0.2)
        window.close()
    }

    func testTheRateCardSaysWhatIsLeft() {
        XCTAssertEqual(RateCard.text(RateStatus(), login: "", hasToken: false), "Not signed in")
        XCTAssertEqual(RateCard.text(RateStatus(), login: "someone", hasToken: true), "@someone")
        XCTAssertTrue(RateCard.text(RateStatus(limit: 60, remaining: 41), login: "", hasToken: false).hasPrefix("Anonymous  ·  41/60"))
        XCTAssertEqual(RateCard.hint(RateStatus(limit: 60, remaining: 41), hasToken: false), "Add a token for 5,000 requests/hour")
        XCTAssertEqual(RateCard.hint(RateStatus(limit: 5000, remaining: 41), hasToken: true), "Requests left this hour")
    }
}
