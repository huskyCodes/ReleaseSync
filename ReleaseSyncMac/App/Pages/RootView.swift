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
            .animation(.easeOut(duration: 0.2), value: nav.drawerApp?.key)
            .navigationTitle("ReleaseSync")
            .navigationSubtitle(nav.page.title)
        }
        .background(escapeToClose)
        .task {
            model.load()
            await model.loadCachedReleases()
            await install.load(releases: model.releases)
            await model.sync()
            await model.checkForUpdates(manual: false)
            await install.reconcile(releases: model.releases)
            scheduler.start()
        }
        .installQuestions()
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
            default: ComingPage(page: page)
            }
        }
    }
}

// MARK: sidebar

struct Sidebar: View {
    @Environment(LibraryModel.self) private var model
    @Environment(Navigator.self) private var nav
    @Environment(InstallModel.self) private var install

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                BrandTile()
                VStack(alignment: .leading, spacing: 1) {
                    Text("ReleaseSync").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                    Text("Apps from GitHub, kept current").font(.system(size: 10.5)).foregroundStyle(Theme.faint).lineLimit(1)
                }
            }
            .padding(.horizontal, 6).padding(.top, 8).padding(.bottom, 18)

            ForEach(Page.primary) { item in
                NavButton(page: item, selected: nav.page == item, badge: badge(item)) { nav.show(item) }
            }
            Spacer(minLength: 12)
            RateCard()
            NavButton(page: .settings, selected: nav.page == .settings, badge: 0) { nav.show(.settings) }
        }
        .padding(.horizontal, 12).padding(.bottom, 12)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func badge(_ item: Page) -> Int {
        guard model.phase == .loaded else { return 0 }
        if item == .tryLater { return model.tryLater.count }
        if item == .updates { return model.apps.filter { !$0.hidden && install.facts($0, model.releases[$0.key]).hasUpdate }.count }
        return 0
    }
}

private struct NavButton: View {
    let page: Page
    let selected: Bool
    let badge: Int
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: page.symbol).font(.system(size: 14, weight: .medium)).frame(width: 24)
                    .foregroundStyle(selected ? Theme.accentText : Theme.dim)
                Text(page.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(selected ? Theme.text : Theme.dim)
                Spacer(minLength: 4)
                if badge > 0 {
                    Text("\(badge)").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 6).frame(minWidth: 20, minHeight: 20).background(Theme.accent, in: Capsule())
                } else if !page.available {
                    Text("Soon").font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.faint)
                }
            }
            .padding(.horizontal, 12).frame(height: 42)
            .background(selected ? Theme.accentSoft : (hovering ? Theme.soft : .clear), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(alignment: .leading) {
                if selected { Capsule().fill(Theme.accent).frame(width: 3, height: 18) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: top bar

struct TopBar: View {
    @Environment(LibraryModel.self) private var model
    @Environment(Toasts.self) private var toasts
    @Environment(AddModel.self) private var add
    @State private var text = ""

    private var buttonText: String {
        if model.isBusy { return "Syncing…" }
        if model.isChecking, let p = model.checkProgress { return "Checking \(p.done)/\(p.total)" }
        return "Check for updates"
    }

    var body: some View {
        HStack(spacing: 14) {
            // the search-and-add box: a link or owner/repo shows the project; anything else searches GitHub
            HStack(spacing: 0) {
                Image(systemName: "magnifyingglass").font(.system(size: 14)).foregroundStyle(Theme.faint).frame(width: 46)
                TextField("Search GitHub, or paste a repository link to add it…", text: $text)
                    .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(Theme.text)
                    .onSubmit { let t = text; text = ""; Task { await add.open(t) } }
                if !text.isEmpty { Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.faint) }.buttonStyle(.plain).padding(.trailing, 14) }
            }
            .frame(height: 44)
            .background(Theme.input, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            .frame(maxWidth: 760)
            .help("Search GitHub, or paste a link or owner/repo and press Return")

            Spacer(minLength: 0)

            Button { Task { await checkNow(model, toasts) } } label: {
                HStack(spacing: 8) {
                    if model.isBusy || model.isChecking { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .medium)) }
                    Text(buttonText)
                }
            }
            .buttonStyle(OutlineButtonStyle(height: 44))
            .disabled(model.isBusy || model.isChecking)
            .help("Check your library and your apps for changes (⌘R)")
        }
        .padding(.horizontal, 28).padding(.top, 16).padding(.bottom, 6)
    }
}

/// The top bar's button: brings the library up to date, then looks for new releases of its apps, and says how it went.
@MainActor
func checkNow(_ model: LibraryModel, _ toasts: Toasts) async {
    await syncNow(model, toasts, quiet: true)
    guard model.phase == .loaded, let summary = await model.checkForUpdates(manual: true) else { return }
    if summary.stoppedEarly, let why = summary.firstError { toasts.show(why, .warn) }
    else if summary.failed > 0 { toasts.show("Checked \(summary.checked) apps. \(summary.failed) couldn't be checked: \(summary.firstError ?? "")", .warn) }
    else { toasts.show(summary.checked == 1 ? "Checked 1 app" : "Checked \(summary.checked) apps", .success) }
}

/// Syncs with the person's other devices if that is turned on, and says if it didn't work. (With syncing off, nothing happens.)
@MainActor
func syncNow(_ model: LibraryModel, _ toasts: Toasts, quiet: Bool = false) async {
    await model.sync()
    switch model.syncState {
    case .idle: if !quiet { toasts.show("Your library is up to date on all your devices", .success) }
    case .failed(let message), .keychainBlocked(let message): toasts.show(message, .error)
    case .needsToken: toasts.show("Syncing needs your GitHub token. Add it in Settings.", .warn)
    case .needsPassphrase: toasts.show("Your synced library is locked. Enter its passphrase in Settings.", .warn)
    case .off, .syncing: break
    }
}

// MARK: toasts

struct ToastStack: View {
    @Environment(Toasts.self) private var toasts

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(toasts.items) { toast in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: symbol(toast.kind)).foregroundStyle(tint(toast.kind)).font(.system(size: 14))
                    Text(toast.message).font(.system(size: 13)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                    Button { toasts.dismiss(toast) } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.faint) }
                        .buttonStyle(.plain).help("Close")
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .frame(minWidth: 260, maxWidth: 420, alignment: .leading)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
                .shadow(color: .black.opacity(0.3), radius: 14, y: 4)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .animation(.easeOut(duration: 0.2), value: toasts.items)
        .allowsHitTesting(!toasts.items.isEmpty)
    }

    private func symbol(_ k: Toasts.Toast.Kind) -> String {
        switch k { case .info: "info.circle.fill"; case .success: "checkmark.circle.fill"; case .warn: "exclamationmark.triangle.fill"; case .error: "xmark.octagon.fill" }
    }
    private func tint(_ k: Toasts.Toast.Kind) -> Color {
        switch k { case .info: Theme.accentText; case .success: Theme.success; case .warn: Theme.warn; case .error: Theme.danger }
    }
}

// MARK: pages that aren't ready, and the screens before there is a library

struct ComingPage: View {
    let page: Page

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: page.title).padding(.horizontal, Theme.pagePadding).padding(.top, 14)
            EmptyMessage(symbol: page.symbol, title: "Coming to the Mac", message: page.comingMessage)
        }
    }
}

struct RateCard: View {
    @Environment(LibraryModel.self) private var model
    @Environment(Navigator.self) private var nav

    var body: some View {
        let r = model.meter.status
        if r.remaining >= 0 {
            let level: Color = r.remaining == 0 ? Theme.danger : (r.remaining < max(100, r.limit / 10) ? Theme.warn : Theme.success)
            Button { nav.show(.settings) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Circle().fill(level).frame(width: 8, height: 8)
                        Text("\(r.remaining.formatted()) of \(r.limit.formatted()) requests left").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    }
                    if let hint { Text(hint).font(.faint).foregroundStyle(Theme.faint).padding(.leading, 16).fixedSize(horizontal: false, vertical: true) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .card(radius: 11, padding: EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
            }
            .buttonStyle(.plain)
            .padding(.bottom, 8)
            .help("GitHub's allowance for this hour. Unchanged apps cost nothing to check.")
        }
    }

    private var hint: String? {
        let r = model.meter.status
        if r.remaining == 0 { return "Checking resumes when it resets" + (r.reset.map { " at " + $0.formatted(date: .omitted, time: .shortened) } ?? "") + "." }
        if r.remaining < max(100, r.limit / 10) { return "Running low. Checks will pause before it runs out." }
        return nil
    }
}
