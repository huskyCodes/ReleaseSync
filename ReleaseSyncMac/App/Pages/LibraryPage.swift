import ReleaseSyncKit
import SwiftUI

struct LibraryPage: View {
    @Environment(LibraryModel.self) private var model
    @Environment(ViewPrefs.self) private var prefs
    @Environment(Navigator.self) private var nav
    @Environment(AppActions.self) private var actions
    @Environment(InstallModel.self) private var install
    @Environment(DiscoverModel.self) private var discover
    @State private var groupFilter: String?
    /// The id of the device whose apps are shown (nil: the whole library).
    @State private var deviceFilter: String?
    /// The group an app is being dragged over.
    @State private var dropTarget: String?

    /// Devices that report what they have installed. A device that has since left the file can no longer be chosen.
    private var reporting: [SyncDevice] { DeviceInventory.reporting(model.devices, peers: model.peers) }
    private var chosenDevice: String? { reporting.contains { $0.id == deviceFilter } ? deviceFilter : nil }

    // what an empty library offers
    @ViewBuilder private var findApps: some View {
        Button { nav.show(.discover) } label: { Label("Browse apps", systemImage: "globe").fixedSize() }.buttonStyle(PrimaryButtonStyle(height: 40))
        Button { nav.show(.scan) } label: { Label("Scan this Mac", systemImage: "magnifyingglass").fixedSize() }.buttonStyle(OutlineButtonStyle(height: 40))
    }
    @ViewBuilder private var bringIn: some View {
        Button { nav.show(.importExport) } label: { Label("Import a list", systemImage: "square.and.arrow.down").fixedSize() }.buttonStyle(OutlineButtonStyle(height: 40))
        Button { discover.openStars() } label: { Label("My GitHub stars", systemImage: "star").fixedSize() }.buttonStyle(OutlineButtonStyle(height: 40)).help("Bring in the projects you've starred on GitHub")
    }

    private func layout(_ status: LibraryLayout.Status, _ group: String?) -> LibraryLayout.Result {
        let there = chosenDevice.map { DeviceInventory.keys(on: reporting, peers: model.peers, only: $0) }
        let facts = model.apps.map { ReleaseFacts($0, model.releases[$0.key], installed: install.installedVersion(for: $0.key)) }      // without the progress of installs, so a download doesn't lay out the page again at every step
        return LibraryLayout.layout(apps: model.apps, customGroups: model.customGroups, releases: model.releases, status: status, groupFilter: group, query: actions.query,
                                    sort: prefs.sort, groupItems: prefs.groupItems, autoGroups: prefs.autoGroups,
                                    installedOnDevice: there, installed: there ?? Set(facts.filter(\.isInstalled).map(\.app.key)),
                                    updatesWaiting: chosenDevice == nil ? Set(facts.filter(\.hasUpdate).map(\.app.key)) : DeviceInventory.updatesWaiting(on: reporting, peers: model.peers, only: chosenDevice))
    }

    /// A filter whose chip has gone (the last hidden app came back, a group was deleted) no longer counts.
    private var result: LibraryLayout.Result {
        let r = layout(actions.status, groupFilter)
        let statusGone = (actions.status == .hidden && r.hidden == 0) || (actions.status == .noMacBuild && r.noMacBuild == 0)
        let groupGone = groupFilter != nil && !r.chips.contains { $0.name == groupFilter }
        return statusGone || groupGone ? layout(statusGone ? .all : actions.status, groupGone ? nil : groupFilter) : r
    }

    var body: some View {
        let r = result
        VStack(alignment: .leading, spacing: 0) {
            if model.apps.isEmpty {
                PageHeader(title: "Library", subtitle: subtitle(r)).padding(.horizontal, Theme.pagePadding).padding(.top, 14)
                EmptyMessage(symbol: "books.vertical", title: "Your library is empty",
                             message: "Paste a GitHub link into the bar above to track and install an app, search GitHub for something new, scan this Mac for apps you already have, or restore a ReleaseSync backup.", brand: true) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { findApps; bringIn }
                        VStack(spacing: 10) { HStack(spacing: 10) { findApps }; HStack(spacing: 10) { bringIn } }
                    }
                    .frame(maxWidth: 720)
                }
                .padding(.bottom, 60)
            } else {
                toolbar(r).padding(.horizontal, Theme.pagePadding).padding(.top, 14).padding(.bottom, 16)
                if r.sections.isEmpty && r.emptyGroups.isEmpty {
                    EmptyMessage(symbol: "magnifyingglass", title: "Nothing matches", message: "Try a different filter or clear the search box.")
                        .padding(.bottom, 80)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(r.sections) { section in sectionView(section, custom: r.chips.contains { $0.custom && $0.name == section.title }) }
                            ForEach(r.emptyGroups, id: \.self) { name in emptyGroup(name) }
                        }
                        .padding(.horizontal, Theme.pagePadding).padding(.bottom, 32)
                    }
                }
            }
        }
    }

    private func subtitle(_ r: LibraryLayout.Result) -> String {
        if model.apps.isEmpty { return "Nothing tracked yet" }
        if actions.status == .hidden && r.hidden > 0 { return "\(r.hidden) hidden \(r.hidden == 1 ? "app" : "apps")  ·  not shown in your library or update alerts" }
        return "\(r.total) \(r.total == 1 ? "app" : "apps")  ·  " + (r.updates == 0 ? "everything is up to date" : "\(r.updates) update\(r.updates == 1 ? "" : "s") available")
            + (r.hidden > 0 ? "  ·  \(r.hidden) hidden" : "")
    }

    // MARK: toolbar

    @ViewBuilder private func toolbar(_ r: LibraryLayout.Result) -> some View {
        @Bindable var prefs = prefs
        VStack(alignment: .leading, spacing: 12) {
            // the search and view controls sit beside the title, or under it in a narrow window
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .bottom, spacing: 16) { title(r).frame(maxWidth: .infinity, alignment: .leading); controls(r) }
                VStack(alignment: .leading, spacing: 12) { title(r); controls(r) }
                VStack(alignment: .leading, spacing: 12) { title(r); controls(r, search: 130, sort: 130) }
            }
            chips(r)
            if !reporting.isEmpty {
                HStack(spacing: 8) {
                    Text("On").font(.label).foregroundStyle(Theme.faint)
                    ChipStrip {
                        Chip(title: "Any device", selected: chosenDevice == nil) { deviceFilter = nil }
                        ForEach(reporting, id: \.id) { d in
                            Chip(title: d.name.isEmpty ? "Unnamed device" : d.name, light: DeviceInventory.isOnline(d, peers: model.peers), selected: chosenDevice == d.id) { deviceFilter = (chosenDevice == d.id ? nil : d.id) }
                        }
                    }
                }
            }
            HStack(spacing: 6) {
                ChipStrip {
                    Chip(title: "All groups", selected: groupFilter == nil || !r.chips.contains { $0.name == groupFilter }) { groupFilter = nil }
                    ForEach(r.chips) { g in
                        Chip(title: g.name, count: g.count, selected: groupFilter == g.name) { groupFilter = (groupFilter == g.name ? nil : g.name) }
                            .opacity(dropTarget == "chip " + g.name ? 0.55 : 1)
                            .dropDestination(for: String.self) { keys, _ in actions.drop(keys, on: g.name) } isTargeted: { mark("chip " + g.name, $0) }
                            .contextMenu { if g.custom { groupMenu(g.name) } }
                    }
                }
                Button { prefs.autoGroups.toggle() } label: { Text("Auto").font(.system(size: 12, weight: .semibold)) }
                    .buttonStyle(AutoToggleStyle(on: prefs.autoGroups)).padding(.leading, 6)
                    .help(prefs.autoGroups ? "Apps are sorted into groups by type automatically. Click to turn that off." : "Automatic groups are off. Click to sort apps into groups by type.")
                Button { actions.askNewGroup() } label: { Label("New group", systemImage: "plus").font(.system(size: 12, weight: .semibold)) }
                    .buttonStyle(OutlineButtonStyle(height: 30)).fixedSize().help("Create your own group")
            }
        }
    }

    private func title(_ r: LibraryLayout.Result) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Library").font(.h1).foregroundStyle(Theme.text)
            Text(subtitle(r)).font(.dim).foregroundStyle(Theme.dim).lineLimit(1)
        }
    }

    private func chips(_ r: LibraryLayout.Result) -> some View {
        ChipFlow(spacing: 8) {
            statusChip("All", r.total, .all)
            statusChip("★ Favorites", r.favorites, .favorites)
            statusChip("Updates", r.updates, .updates)
            statusChip("Installed", r.installed, .installed)
            statusChip("Not installed", r.total - r.installed, .notInstalled)
            if r.noMacBuild > 0 { statusChip("No Mac build", r.noMacBuild, .noMacBuild) }
            if r.hidden > 0 { statusChip("Hidden", r.hidden, .hidden) }
        }
    }

    private func statusChip(_ name: String, _ count: Int, _ status: LibraryLayout.Status) -> some View {
        Chip(title: name, count: count, selected: actions.status == status) { actions.status = status }
    }

    private func controls(_ r: LibraryLayout.Result, search: CGFloat = 220, sort: CGFloat = 150) -> some View {
        @Bindable var prefs = prefs
        @Bindable var actions = actions
        return HStack(spacing: 10) {
            SearchBox(prompt: "Search your library…", text: $actions.query, width: search)
            SortMenu(choices: ViewPrefs.librarySorts.map { ($0, $0) }, selection: $prefs.sort, help: "Sort by", width: sort)
            IconButton(symbol: "rectangle.3.group", help: "Group apps into sections", size: 36, selected: prefs.groupItems) { prefs.groupItems.toggle() }
            if prefs.groupItems {
                HStack(spacing: 0) {
                    IconButton(symbol: "chevron.up.2", help: "Fold all sections") { prefs.foldedSections = Set(r.sections.map(\.title)) }
                    IconButton(symbol: "chevron.down.2", help: "Open all sections") { prefs.foldedSections = [] }
                }
                .padding(2).background(Theme.soft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            IconSwitch(options: [.init(value: .grid, symbol: "square.grid.2x2", help: "Grid view"), .init(value: .list, symbol: "list.bullet", help: "List view")], selection: $prefs.viewMode)
        }
    }

    // MARK: sections and cards

    @ViewBuilder private func sectionView(_ section: LibraryLayout.Section, custom: Bool) -> some View {
        let open = Binding(get: { !prefs.foldedSections.contains(section.title) }, set: { if $0 { prefs.foldedSections.remove(section.title) } else { prefs.foldedSections.insert(section.title) } })
        let titled = prefs.groupItems && !section.title.isEmpty
        let content = VStack(alignment: .leading, spacing: 10) {
            if titled { SectionHeader(title: section.title, count: section.apps.count, open: open).contextMenu { if custom { groupMenu(section.title) } } }
            if open.wrappedValue || !titled {
                if prefs.viewMode == .grid {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Theme.gridMin, maximum: .infinity), spacing: Theme.panelGap, alignment: .top)], spacing: Theme.panelGap) {
                        ForEach(section.apps, id: \.key) { AppCard(app: $0) }
                    }
                } else {
                    LazyVStack(spacing: Theme.panelGap) { ForEach(section.apps, id: \.key) { AppRow(app: $0) } }
                }
            }
        }
        .padding(.bottom, 24)
        if titled { content.modifier(dropping(on: section.title)) } else { content }
    }

    /// Lets an app be dropped on a whole section.
    private func dropping(on group: String) -> DropOnGroup {
        DropOnGroup(glowing: dropTarget == "section " + group, drop: { actions.drop($0, on: group) }, over: { mark("section " + group, $0) })
    }

    private func mark(_ target: String, _ over: Bool) { if over { dropTarget = target } else if dropTarget == target { dropTarget = nil } }

    /// Rename or delete one of the person's own groups.
    @ViewBuilder private func groupMenu(_ name: String) -> some View {
        Button { actions.askRenameGroup(name) { new in if groupFilter == name { groupFilter = new } } } label: { Label("Rename", systemImage: "pencil") }
        Button { actions.askDeleteGroup(name) } label: { Label("Delete group", systemImage: "trash") }
    }

    private func emptyGroup(_ name: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.faint)
                Text(name).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.text)
                Text("0").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.dim).padding(.horizontal, 8).background(Theme.soft, in: Capsule())
            }
            .contentShape(Rectangle()).contextMenu { groupMenu(name) }
            Text("Nothing here yet. Drag an app onto this group, or right-click an app and choose Move to group.").font(.dim).foregroundStyle(Theme.dim).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18).padding(.vertical, 16)
                .background(Theme.soft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        }
        .padding(.bottom, 24)
        .modifier(dropping(on: name))
    }
}

/// A place in the library where an app can be dropped to move it to a group. It fades a little while an app is held over it.
private struct DropOnGroup: ViewModifier {
    let glowing: Bool
    let drop: ([String]) -> Bool
    let over: (Bool) -> Void

    func body(content: Content) -> some View {
        content.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()).opacity(glowing ? 0.55 : 1)
            .dropDestination(for: String.self) { keys, _ in drop(keys) } isTargeted: { over($0) }
    }
}

extension RelativeDateTimeFormatter {
    static let short: RelativeDateTimeFormatter = { let f = RelativeDateTimeFormatter(); f.unitsStyle = .full; f.dateTimeStyle = .named; return f }()
}

private struct AutoToggleStyle: ButtonStyle {
    let on: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(on ? Theme.accentText : Theme.dim)
            .padding(.horizontal, 12).frame(height: 30)
            .background(on ? Theme.accentSoft : (configuration.isPressed ? Theme.softHover : .clear), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

/// A pop-up list that looks like the Windows combo box. Without a width it fills the space it is given.
struct SortMenu: View {
    let choices: [(name: String, key: String)]
    @Binding var selection: String
    let help: String
    var width: CGFloat? = 150

    var body: some View {
        Menu {
            Picker(help, selection: $selection) { ForEach(choices, id: \.key) { Text($0.name).tag($0.key) } }.pickerStyle(.inline).labelsHidden()
        } label: {
            HStack {
                Text(choices.first { $0.key == selection }?.name ?? selection).font(.system(size: 13)).foregroundStyle(Theme.text).lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.faint)
            }
            .padding(.horizontal, 12).frame(width: width, height: 36).frame(maxWidth: width == nil ? .infinity : nil)
            .background(Theme.input, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .help(help)
    }
}
