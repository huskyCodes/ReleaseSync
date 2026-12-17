import ReleaseSyncKit
import SwiftUI

/// What can be done with an app, in the order of the Windows app's menu. Used for a right click on a card and for the "…" buttons.
struct AppMenu: View {
    @Environment(AppActions.self) private var actions
    @Environment(InstallModel.self) private var install
    let app: SyncApp
    /// Left out where the details are already open.
    var offersDetails = true

    var body: some View {
        let facts = actions.facts(app), busy = actions.isBusy(app), here = facts.isInstalled && install.canOpen(app)
        if busy { item("Cancel", "xmark") { install.cancel(app) } }
        if !busy, let title = facts.actionText { item(title, "arrow.down.circle") { Task { await actions.installOrUpdate(app) } } }
        if !busy, here { item(facts.launchText, facts.openSymbol) { actions.open(app) } }
        if facts.isInstalled { item("Show in Finder", "folder") { actions.showLocation(app) } }
        item("Check for updates", "arrow.clockwise") { Task { await actions.check(app) } }.disabled(actions.checking.contains(app.key))
        if offersDetails { OpenDetailsItem(app: app) }
        Divider()
        item(app.pinned ? "Remove from favorites" : "Add to favorites", app.pinned ? "star.fill" : "star") { Task { await actions.toggleFavorite(app) } }
        Menu { GroupItems(app: app) } label: { Label("Move to group", systemImage: "list.bullet") }
        Divider()
        Menu { manage(facts, busy: busy, here: here) } label: { Label("Manage", systemImage: "gearshape") }
        Menu { project } label: { Label("Project", systemImage: "globe") }
        Divider()
        item(app.hidden ? "Unhide" : "Hide from library", app.hidden ? "eye" : "eye.slash") { Task { await actions.toggleHidden(app) } }
        item(facts.isInstalled ? "Stop tracking (keeps it installed)" : "Stop tracking", "xmark") { actions.askRemove(app) }.disabled(busy)
        if facts.isInstalled { item("Uninstall from this Mac", "trash") { actions.askUninstall(app) }.disabled(busy) }
    }

    @ViewBuilder private func manage(_ facts: ReleaseFacts, busy: Bool, here: Bool) -> some View {
        if facts.hasUpdate || facts.isSkipped { item(facts.isSkipped ? "Stop skipping \(facts.latestTag)" : "Skip this version", "forward.end") { Task { await actions.toggleSkip(app) } } }
        if actions.canReinstall(app) { item(facts.reinstallText, "arrow.triangle.2.circlepath") { actions.askReinstall(app) } }
        if here { item("Move to another folder…", "folder.badge.gearshape") { Task { await actions.move(app) } }.disabled(busy) }
        if facts.hasRelease && facts.installed != facts.latestTag { item("Mark as installed", "checkmark") { Task { await actions.markInstalled(app) } }.disabled(busy) }
        if !here && !app.trackSource { item("Show where it is…", "scope") { Task { await actions.locate(app) } }.disabled(busy) }
        item("Change repository…", "arrow.left.arrow.right") { actions.changeRepository(app) }.disabled(busy)
        item(facts.followText, "chevron.left.forwardslash.chevron.right") { Task { await actions.toggleSource(app) } }.disabled(busy)
    }

    @ViewBuilder private var project: some View {
        if let show = actions.showDetails { item("Repository details", "info.circle") { show(app) } }
        if let show = actions.showDeveloper, app.source == "github" { item("More from this developer", "person") { show(app) } }
        if app.url != nil { item("Open on \(RepoLinks.sourceName(app.source))", "arrow.up.right.square") { actions.openPage(app) } }
        if let page = actions.releasesPage(app) { item("Releases page", "tag") { actions.openLink(page) } }
        if app.url != nil { item("Copy link", "link") { actions.copyLink(app) } }
    }

    private func item(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: symbol) }
    }
}

private struct OpenDetailsItem: View {
    @Environment(Navigator.self) private var nav
    let app: SyncApp
    var body: some View { Button { nav.open(app) } label: { Label("Open details", systemImage: "info.circle") } }
}

/// The groups to move an app to, with a tick at the one it is in.
struct GroupItems: View {
    @Environment(AppActions.self) private var actions
    let app: SyncApp

    var body: some View {
        ForEach(actions.groupChoices, id: \.name) { choice in
            Toggle(choice.title, isOn: Binding(get: { (app.group ?? "") == choice.name }, set: { _ in Task { await actions.moveToGroup(app, choice.name) } }))
        }
        Divider()
        Button("New group…") { actions.askNewGroup(for: app) }
    }
}

/// The "…" button with the app's menu.
struct MoreButton: View {
    let app: SyncApp
    var size: CGFloat = 28
    var offersDetails = true
    @State private var hovering = false

    var body: some View {
        Menu { AppMenu(app: app, offersDetails: offersDetails) } label: {
            Image(systemName: "ellipsis").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.dim).frame(width: size, height: size)
                .background(hovering ? Theme.soft : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous)).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("More actions").accessibilityLabel("More actions")
        .onHover { hovering = $0 }
    }
}

/// The star that adds an app to the favorites or takes it out.
struct StarButton: View {
    @Environment(AppActions.self) private var actions
    let app: SyncApp
    var size: CGFloat = 28

    var body: some View {
        IconButton(symbol: app.pinned ? "star.fill" : "star", help: app.pinned ? "Remove from favorites" : "Add to favorites", size: size, tint: app.pinned ? Theme.warn : nil) {
            Task { await actions.toggleFavorite(app) }
        }
    }
}
