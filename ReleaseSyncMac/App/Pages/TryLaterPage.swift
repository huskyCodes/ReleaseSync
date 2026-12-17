import ReleaseSyncKit
import SwiftUI

struct TryLaterPage: View {
    @Environment(LibraryModel.self) private var model
    @Environment(ViewPrefs.self) private var prefs
    @Environment(Navigator.self) private var nav
    @Environment(AppActions.self) private var actions

    private var result: LibraryLayout.TryResult {
        LibraryLayout.tryLater(model.tryLater, type: actions.tryType, query: actions.tryQuery, sort: prefs.trySort, group: prefs.tryGroup)
    }

    var body: some View {
        let r = result
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                PageHeader(title: "Try later", subtitle: "Projects you want to look at, saved without adding or installing anything.")
                if !model.tryLater.isEmpty { toolbar(r).padding(.top, 16) }
            }
            .padding(.horizontal, Theme.pagePadding).padding(.top, 14).padding(.bottom, 12)

            if model.tryLater.isEmpty {
                EmptyMessage(symbol: "bookmark", title: "Nothing saved yet", message: "Heard about something but not sure yet? Choose “Save to try later” on any Discover result, or “Try later” when you paste a link. It waits here, and shows up marked when you browse.") {
                    Button("Browse apps") { nav.show(.discover) }.buttonStyle(PrimaryButtonStyle())
                }.padding(.bottom, 60)
            } else if r.sections.isEmpty {
                EmptyMessage(symbol: "magnifyingglass", title: "Nothing matches", message: "Try a different search or type.") {
                    Button("Clear filters") { actions.tryQuery = ""; actions.tryType = "" }.buttonStyle(OutlineButtonStyle())
                }.padding(.bottom, 60)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) { ForEach(r.sections, id: \.title) { sectionView($0.title, $0.items) } }
                        .padding(.horizontal, Theme.pagePadding).padding(.bottom, 32)
                }
            }
        }
        .onChange(of: model.tryLater.count) { _, _ in if !actions.tryType.isEmpty && !model.tryLater.contains(where: { LibraryLayout.category($0) == actions.tryType }) { actions.tryType = "" } }
    }

    private func toolbar(_ r: LibraryLayout.TryResult) -> some View {
        @Bindable var prefs = prefs
        return VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { controls(r); Spacer(minLength: 8); shown(r) }
                VStack(alignment: .leading, spacing: 10) { HStack(spacing: 10) { controls(r) }; shown(r) }
                VStack(alignment: .leading, spacing: 10) { HStack(spacing: 10) { controls(r, search: 130, sort: 130) }; shown(r) }
            }
            ChipStrip {
                ForEach(r.types) { t in Chip(title: t.name.isEmpty ? "All" : t.name, count: t.count, selected: actions.tryType == t.name) { actions.tryType = t.name } }
            }
        }
    }

    private func controls(_ r: LibraryLayout.TryResult, search: CGFloat = 300, sort: CGFloat = 160) -> some View {
        @Bindable var prefs = prefs
        @Bindable var actions = actions
        return Group {
            SearchBox(prompt: "Search your saved projects…", text: $actions.tryQuery, width: search)
            SortMenu(choices: ViewPrefs.trySorts.map { ($0.name, $0.key) }, selection: $prefs.trySort, help: "Sort by", width: sort)
            IconButton(symbol: "rectangle.3.group", help: "Group into sections by type", size: 36, selected: prefs.tryGroup) { prefs.tryGroup.toggle() }
            if prefs.tryGroup {
                HStack(spacing: 0) {
                    IconButton(symbol: "chevron.up.2", help: "Fold all sections") { actions.tryFolded = Set(r.sections.map(\.title)) }
                    IconButton(symbol: "chevron.down.2", help: "Open all sections") { actions.tryFolded = [] }
                }
                .padding(2).background(Theme.soft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            IconSwitch(options: [.init(value: .grid, symbol: "square.grid.2x2", help: "Grid view"), .init(value: .list, symbol: "list.bullet", help: "List view")], selection: $prefs.tryViewMode)
        }
    }

    private func shown(_ r: LibraryLayout.TryResult) -> some View {
        Text(r.shown == r.total ? "\(r.total) saved" : "Showing \(r.shown) of \(r.total)").font(.faint).foregroundStyle(Theme.faint)
    }

    @ViewBuilder private func sectionView(_ title: String, _ items: [TryLaterItem]) -> some View {
        let open = Binding(get: { !actions.tryFolded.contains(title) }, set: { if $0 { actions.tryFolded.remove(title) } else { actions.tryFolded.insert(title) } })
        VStack(alignment: .leading, spacing: 10) {
            if prefs.tryGroup && !title.isEmpty { SectionHeader(title: title, count: items.count, open: open) }
            if open.wrappedValue || !prefs.tryGroup {
                if prefs.tryViewMode == .grid {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Theme.wideMin, maximum: .infinity), spacing: Theme.panelGap, alignment: .top)], spacing: Theme.panelGap) {
                        ForEach(items, id: \.key) { TryCard(item: $0) }
                    }
                } else {
                    LazyVStack(spacing: Theme.panelGap) { ForEach(items, id: \.key) { TryRow(item: $0) } }
                }
            }
        }
        .padding(.bottom, 24)
    }
}

/// Details, more from the developer, the project's page, and taking it off the list.
private struct TryButtons: View {
    @Environment(AddModel.self) private var add
    @Environment(RepoDetailsModel.self) private var details
    @Environment(DiscoverModel.self) private var discover
    @Environment(\.openURL) private var openURL
    let item: TryLaterItem
    /// Keeps the buttons of all rows under each other, also where one of them doesn't apply.
    var aligned = false
    var body: some View {
        HStack(spacing: 2) {
            IconButton(symbol: "info.circle", help: "Repository details", size: 30) { Task { await details.open(item) } }
            if item.source == "github" { IconButton(symbol: "person.2", help: "More from this developer", size: 30) { discover.showOwner(source: item.source, login: item.owner) } }
            else if aligned { Color.clear.frame(width: 30, height: 30) }
            if let url = item.url { IconButton(symbol: "arrow.up.right.square", help: "Open project page", size: 30) { openURL(url) } }
            IconButton(symbol: "trash", help: "Remove from this list", size: 30) { Task { await add.removeFromTryLater(item) } }
        }
        .fixedSize()
    }
}

private struct TryMenu: View {
    @Environment(AddModel.self) private var add
    @Environment(RepoDetailsModel.self) private var details
    @Environment(DiscoverModel.self) private var discover
    let item: TryLaterItem
    var body: some View {
        Button("Add to library…") { Task { await add.open(item) } }
        Button("Details") { Task { await details.open(item) } }
        Divider()
        if item.source == "github" { Button("More from this developer") { discover.showOwner(source: item.source, login: item.owner) } }
        if let url = item.url { Link("Open on \(RepoLinks.sourceName(item.source))", destination: url) }
        Divider()
        Button("Remove from Try later") { Task { await add.removeFromTryLater(item) } }
    }
}

/// The person's own note. It is saved when they leave the field or press Return.
private struct NoteField: View {
    @Environment(AddModel.self) private var add
    let item: TryLaterItem
    let prompt: String
    var lines = 1
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(prompt, text: $text, axis: lines > 1 ? .vertical : .horizontal).textFieldStyle(.plain).font(.system(size: 12.5)).lineLimit(1...lines).focused($focused)
            .padding(.horizontal, 12).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.input, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(focused ? Theme.accent : Theme.line, lineWidth: 1))
            .onAppear { text = item.note ?? "" }
            .onChange(of: item.note) { _, new in if !focused { text = new ?? "" } }
            .onChange(of: focused) { _, now in if !now { save() } }
            .onSubmit { focused = false; save() }
            .onDisappear { save() }
            .accessibilityLabel("Note about \(item.repo)")
    }

    private func save() { let note = text, item = item; Task { await add.setNote(note, for: item) } }
}

private struct StatsLine: View {
    let item: TryLaterItem
    var body: some View {
        HStack(spacing: 10) {
            if item.stars > 0 {
                HStack(spacing: 5) {
                    Image(systemName: "star.fill").font(.system(size: 11)).foregroundStyle(Theme.warn)
                    Text(item.stars.compact).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text)
                }
            }
            if let language = item.language, !language.isEmpty { Pill(text: language) }
            Pill(text: LibraryLayout.category(item), kind: .accent).help("Type of project")
            Text("Saved \(item.savedAt.friendlyAgo)").font(.faint).foregroundStyle(Theme.faint).lineLimit(1)
        }
    }
}

struct TryCard: View {
    @Environment(AddModel.self) private var add
    @Environment(LibraryModel.self) private var model
    let item: TryLaterItem

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                Avatar(name: item.repo, url: model.isDemo ? nil : item.avatarUrl.flatMap(URL.init(string:)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.repo).font(.cardTitle).foregroundStyle(Theme.text).lineLimit(1)
                    Text(item.source == "github" ? item.fullName : "\(item.fullName) · \(RepoLinks.sourceName(item.source))").font(.faint).foregroundStyle(Theme.faint).lineLimit(1)
                }
                Spacer(minLength: 0)
                TryButtons(item: item)
            }
            Text(isBlankText(item.description) ? " " : item.description!).font(.dim).foregroundStyle(Theme.dim).lineLimit(2)
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .topLeading).padding(.vertical, 12)
            StatsLine(item: item)
            NoteField(item: item, prompt: "Add a note: who recommended it, why you want it…", lines: 3).padding(.top, 14)
            Button { Task { await add.open(item) } } label: { Text("Add to library").frame(maxWidth: .infinity) }.buttonStyle(PrimaryButtonStyle()).padding(.top, 10)
                .help("Look at what it offers and add it to your library")
        }
        .card()
        .contextMenu { TryMenu(item: item) }
    }
}

struct TryRow: View {
    @Environment(AddModel.self) private var add
    @Environment(LibraryModel.self) private var model
    let item: TryLaterItem

    var body: some View {
        // the stats go first when there is less room, then the note moves under the rest
        ViewThatFits(in: .horizontal) {
            row(stats: true, note: 200)
            row(stats: false, note: 160)
            VStack(spacing: 10) { row(stats: false, note: nil); NoteField(item: item, prompt: "Add a note…") }
        }
            .card(radius: Theme.rowRadius, padding: EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
            .contextMenu { TryMenu(item: item) }
    }

    private func row(stats: Bool, note: CGFloat?) -> some View {
        HStack(spacing: 14) {
            Avatar(name: item.repo, size: Theme.rowAvatar, url: model.isDemo ? nil : item.avatarUrl.flatMap(URL.init(string:)))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.fullName).font(.h3).foregroundStyle(Theme.text).lineLimit(1)
                Text(isBlankText(item.description) ? RepoLinks.sourceName(item.source) : item.description!).font(.faint).foregroundStyle(Theme.faint).lineLimit(1)
            }
            .frame(minWidth: 180, idealWidth: 180, maxWidth: .infinity, alignment: .leading)
            if stats {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        if item.stars > 0 {
                            Image(systemName: "star.fill").font(.system(size: 11)).foregroundStyle(Theme.warn)
                            Text(item.stars.compact).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text)
                        }
                        Pill(text: LibraryLayout.category(item), kind: .accent)
                    }
                    Text("Saved \(item.savedAt.friendlyAgo)").font(.faint).foregroundStyle(Theme.faint).lineLimit(1)
                }
                .frame(width: 180, alignment: .leading)
            }
            if let note { NoteField(item: item, prompt: "Add a note…").frame(width: note) }
            TryButtons(item: item, aligned: true)
            Button("Add") { Task { await add.open(item) } }.buttonStyle(PrimaryButtonStyle(height: 30)).help("Look at what it offers and add it to your library")
        }
    }
}
