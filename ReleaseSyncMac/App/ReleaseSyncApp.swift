import ReleaseSyncKit
import SwiftUI

@main
struct ReleaseSyncApp: App {
    @State private var models: AppModels

    init() {
        // under tests the app is only a host: it must not read the real library or Keychain (macOS may ask permission and wait for an answer)
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { _models = State(initialValue: .blank()); return }
        #if DEBUG
        // `--demo` shows a made-up library, so the app can be tried and photographed without touching anything; `--page <name>` opens a page
        let models = CommandLine.arguments.contains("--demo") ? AppModels.demo() : AppModels.live()
        if CommandLine.arguments.contains("--drawer") { models.nav.drawerApp = models.library.apps.first }
        if let i = CommandLine.arguments.firstIndex(of: "--page"), i + 1 < CommandLine.arguments.count, let page = Page(rawValue: CommandLine.arguments[i + 1]) { models.nav.page = page }
        _models = State(initialValue: models)
        #else
        _models = State(initialValue: .live())
        #endif
    }

    private var nav: Navigator { models.nav }
    private var model: LibraryModel { models.library }

    var body: some Scene {
        WindowGroup {
            RootView()
                .models(models)
                .preferredColorScheme(models.prefs.appearance == .system ? nil : (models.prefs.appearance == .dark ? .dark : .light))
                #if DEBUG
                .task { await WindowSnapshot.takeIfAsked() }
                #endif
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {}
            // the Windows app keeps Settings in its sidebar; on the Mac ⌘, goes to the same page
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { nav.show(.settings) }.keyboardShortcut(",", modifiers: .command)
            }
            CommandMenu("Library") {
                Button("Check for Updates") { Task { await checkNow(model, models.toasts) } }.keyboardShortcut("r", modifiers: .command).disabled(model.isBusy || model.isChecking)
                Divider()
                ForEach(Page.primary) { page in
                    Button(page.title) { nav.show(page) }.keyboardShortcut(KeyEquivalent(Character(String((Page.primary.firstIndex(of: page) ?? 0) + 1))), modifiers: .command)
                }
            }
        }
    }
}
