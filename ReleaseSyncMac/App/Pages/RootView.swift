import AppKit
import ReleaseSyncKit
import SwiftUI

struct RootView: View {
    @Environment(LibraryModel.self) private var model
    @Environment(ViewPrefs.self) private var prefs
    @Environment(Toasts.self) private var toasts
    @Environment(Navigator.self) private var nav
    @Environment(InstallModel.self) private var install
    @Environment(AddModel.self) private var add
    @Environment(UpdateScheduler.self) private var scheduler

    var body: some View {
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 220, ideal: 252, max: 300)
        } detail: {
            ZStack(alignment: .trailing) {
                VStack(spacing: 0) {
                    TopBar()
                    PageHost(page: nav.page)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .background(Theme.bg)

                if let app = nav.drawerApp {
                    Theme.scrim.ignoresSafeArea().onTapGesture { nav.closeDrawer() }.transition(.opacity)
                    DetailDrawer(app: app, close: { nav.closeDrawer() })
                        .frame(width: 440)
                        .background(Theme.surface)
                        .overlay(alignment: .leading) { Rectangle().fill(Theme.line).frame(width: 1) }
                        .shadow(color: .black.opacity(0.35), radius: 24)
                        .transition(.move(edge: .trailing))
                }
                ToastStack()
            }
            .animation(prefs.reduceMotion ? nil : .easeOut(duration: 0.2), value: nav.drawerApp?.key)
            .navigationTitle("ReleaseSync")
            .navigationSubtitle(nav.page.title)
        }
        .background(escapeToClose)
        .task {
            model.load()
            await model.loadCachedReleases()
            await install.load(releases: model.releases)
            await scheduler.begin()
        }
        .installQuestions()
        .appPrompts()
        .sheet(isPresented: Binding(get: { add.isOpen }, set: { if !$0 { add.close() } })) { AddSheet() }
        .onChange(of: model.doc?.apps.map(\.key)) { _, keys in if let d = nav.drawerApp, keys?.contains(d.key) != true { nav.closeDrawer() } }
        .frame(minWidth: 820, minHeight: 520)
    }

    /// Esc closes the details drawer.
    private var escapeToClose: some View {
        Button("") { nav.closeDrawer() }.keyboardShortcut(.escape, modifiers: []).opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
    }
}

struct PageHost: View {
    @Environment(LibraryModel.self) private var model
    let page: Page

    var body: some View {
        Group {
            switch page {
            case .library, .tryLater:
                if model.phase == .loaded {
                    if page == .library { LibraryPage() } else { TryLaterPage() }
                } else { VStack(spacing: 14) { ProgressView(); Text("Opening your library…").font(.dim).foregroundStyle(Theme.dim) }.frame(maxWidth: .infinity, maxHeight: .infinity) }
            case .discover: DiscoverPage()
            case .updates: UpdatesPage()
            case .scan: ScanPage()
            case .importExport: ImportExportPage()
            case .activity: ActivityPage()
            case .settings: SettingsPage()
            }
        }
    }
}
