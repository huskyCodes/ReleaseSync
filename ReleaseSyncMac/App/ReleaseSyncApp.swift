import ReleaseSyncKit
import SwiftUI

/// The app's menus. The window and everything around it belong to `AppDelegate`, which also decides between the real library, the demo
/// and the empty app that hosts the tests.
@main
struct ReleaseSyncApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    private var models: AppModels { delegate.models }
    private var nav: Navigator { models.nav }

    var body: some Scene {
        // an app needs a scene to carry its menus; Settings is a page in the window, as on Windows, so this one is never opened
        Settings { EmptyView() }
            .commands {
                CommandGroup(replacing: .appInfo) { Button("About ReleaseSync") { About.show() } }
                CommandGroup(replacing: .appSettings) {
                    Button("Settings…") { show(.settings) }.keyboardShortcut(",", modifiers: .command)
                }
                CommandGroup(replacing: .newItem) {
                    Button("Open ReleaseSync") { delegate.showWindow() }.keyboardShortcut("0", modifiers: [.command, .option])
                }
                CommandGroup(after: .pasteboard) {
                    Divider()
                    Button("Find or Add…") { delegate.showWindow(); nav.focusSearch() }.keyboardShortcut("f", modifiers: .command)
                }
                CommandGroup(replacing: .sidebar) {
                    Button("Collapse or Expand Sidebar") { models.prefs.sidebarCollapsed.toggle() }.keyboardShortcut("s", modifiers: [.command, .control])
                    Divider()
                    Button("Bigger") { models.prefs.stepInterfaceSize(1) }.keyboardShortcut("+", modifiers: .command)
                    Button("Smaller") { models.prefs.stepInterfaceSize(-1) }.keyboardShortcut("-", modifiers: .command)
                    Button("Actual Size") { models.prefs.interfaceScale = 1 }.keyboardShortcut("0", modifiers: .command)
                    Divider()
                }
                CommandMenu("Library") {
                    LibraryCommands(models: models, show: show)
                }
                CommandGroup(replacing: .help) {
                    Button("ReleaseSync Help") { NSWorkspace.shared.open(SelfUpdate.projectPage) }
                }
            }
    }

    private func show(_ page: Page) { nav.closeDrawer(); nav.show(page); delegate.showWindow() }
}

/// A view of its own, so its items follow what the app is doing.
private struct LibraryCommands: View {
    let models: AppModels
    let show: (Page) -> Void

    var body: some View {
        Button("Check for Updates") { Task { await models.scheduler.checkNow() } }.keyboardShortcut("r", modifiers: .command).disabled(models.library.isBusy || models.library.isChecking)
        Button("Update All") { show(.updates); Task { await models.scheduler.updateAll() } }.keyboardShortcut("u", modifiers: [.command, .shift]).disabled(models.scheduler.waiting.isEmpty || models.scheduler.isUpdatingAll)
        Divider()
        ForEach(Array(Page.primary.enumerated()), id: \.element) { i, page in
            Button(page.title) { show(page) }.keyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: .command)
        }
    }
}

enum About {
    static let line = "An independent project, not affiliated with or endorsed by GitHub, GitLab, Codeberg, VirusTotal or Apple."

    /// The standard About window: the icon, the name, the version, and who this isn't.
    @MainActor static func show() {
        let style = NSMutableParagraphStyle(); style.alignment = .center
        let credits = NSAttributedString(string: "Track, install and update apps straight from GitHub releases.\n\n" + line,
                                         attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style])
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }
}
