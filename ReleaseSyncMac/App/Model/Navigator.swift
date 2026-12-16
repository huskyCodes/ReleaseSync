import Observation
import ReleaseSyncKit

/// Which page is showing and which app's details are open. Shared so the menu bar (⌘,) and the screens can change it.
@MainActor
@Observable
final class Navigator {
    var page: Page
    var drawerApp: SyncApp?
    var settingsSection = SettingsPage.Section.general
    /// Counts the times ⌘F was pressed; the search box at the top takes the keyboard each time it changes.
    private(set) var searchRequests = 0

    init(page: Page = .library) { self.page = page }

    func show(_ page: Page) { self.page = page }
    func showSettings(_ section: SettingsPage.Section) { settingsSection = section; page = .settings }
    func focusSearch() { searchRequests += 1 }
    func open(_ app: SyncApp) { drawerApp = app }
    func closeDrawer() { drawerApp = nil }
}
