import AppKit
import ReleaseSyncKit
import SwiftUI

struct RootView: View {
    @Environment(LibraryModel.self) private var model
    @Environment(ViewPrefs.self) private var prefs
    @Environment(Navigator.self) private var nav
    /// In a small window the sidebar shows icons only, until the person opens it there.
    @State private var openedWhileSmall = false

    static let compactBelow: CGFloat = 980, narrowBelow: CGFloat = 1180

    var body: some View {
        GeometryReader { space in
            let small = space.size.width < Self.compactBelow
            let compact = small ? !openedWhileSmall : prefs.sidebarCollapsed
            let toggle = { if small { openedWhileSmall.toggle() } else { prefs.sidebarCollapsed.toggle() } }
            ZStack(alignment: .trailing) {
                HStack(spacing: 0) {
                    Sidebar(compact: compact, toggle: toggle)
                        .frame(width: compact ? 76 : 252)
                        .background(Theme.surface.ignoresSafeArea())
                        .overlay(alignment: .trailing) { Rectangle().fill(Theme.line).frame(width: 1).ignoresSafeArea() }
                    VStack(spacing: 0) {
                        TopBar(sidebarHidden: compact, narrow: space.size.width < Self.narrowBelow, toggleSidebar: toggle)
                        PageHost(page: nav.page).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(maxWidth: .infinity)
                }
                .animation(Theme.motion(.easeOut(duration: 0.18)), value: compact)
                .accessibilityHidden(nav.drawerApp != nil)      // covered by the details, so VoiceOver can't press anything there either

                if let app = nav.drawerApp {
                    Theme.scrim.ignoresSafeArea().onTapGesture { nav.closeDrawer() }.transition(.opacity)
                    DetailDrawer(app: app, close: { nav.closeDrawer() })
                        .titleBarPadding()
                        .frame(width: 440)
                        .background(Theme.surface.ignoresSafeArea())
                        .overlay(alignment: .leading) { Rectangle().fill(Theme.line).frame(width: 1).ignoresSafeArea() }
                        .shadow(color: .black.opacity(0.35), radius: 24)
                        .transition(.move(edge: .trailing))
                }
                ToastStack()
            }
            .animation(Theme.motion(.easeOut(duration: 0.22)), value: nav.drawerApp?.key)
            .onChange(of: small) { _, _ in openedWhileSmall = false }
        }
        .background(Theme.bg.ignoresSafeArea())
        .background(escapeToClose)
        .tint(Theme.accent)
        .task { model.load() }
        .installQuestions()
        .projectSheets()
        .appPrompts()
        .onChange(of: model.doc?.apps.map(\.key)) { _, keys in if let d = nav.drawerApp, keys?.contains(d.key) != true { nav.closeDrawer() } }
    }

    /// Esc closes the details drawer. (With no drawer open the key is left to whatever has the keyboard.)
    private var escapeToClose: some View {
        Button("") { nav.closeDrawer() }.keyboardShortcut(.escape, modifiers: []).opacity(0).frame(width: 0, height: 0).accessibilityHidden(true).disabled(nav.drawerApp == nil)
    }
}

private struct TitleBarPadding: ViewModifier {
    @Environment(\.titleBarHeight) private var height
    func body(content: Content) -> some View { content.padding(.top, height) }
}

extension View {
    /// Keeps clear of the window's three buttons.
    func titleBarPadding() -> some View { modifier(TitleBarPadding()) }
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
