import AppKit
import ReleaseSyncKit
import SwiftUI

extension AddModel {
    /// Until the Add window learns to take the app that is already here (delete this when it does).
    func open(_ input: String, existing: ScannedApp?) async { await open(input) }
}

struct ScanPage: View {
    @Environment(LibraryModel.self) private var model
    @Environment(ScanModel.self) private var scan
    @Environment(ViewPrefs.self) private var prefs
    @Environment(Toasts.self) private var toasts
    @Environment(Navigator.self) private var nav
    @State private var linking: ScanModel.Row?

    var body: some View {
        let parts = scan.sections
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    PageHeader(title: "Scan this Mac", subtitle: "Find apps you already have that come from GitHub, and link them here so ReleaseSync can tell you when updates are out.")
                        .padding(.bottom, 18)
                    startCard
                    if scan.lastScan != nil {
                        filters(parts.counts).padding(.top, 20)
                        if parts.counts[.linked] == 0, parts.counts[.inLibrary] == 0, parts.counts[.guesses] == 0, scan.query.isEmpty, scan.filter == .all {
                            Text("None of your apps link straight to a project. That's common: many don't say where they come from. Use “Find on GitHub” below to look apps up by name.")
                                .font(.system(size: 13)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 18).padding(.vertical, 14).frame(maxWidth: .infinity, alignment: .leading)
                                .background(Theme.soft, in: RoundedRectangle(cornerRadius: 12, style: .continuous)).padding(.top, 16)
                        }
                        linked(parts.linked)
                        guesses(parts.guesses)
                        if scan.filter == .all || scan.filter == .other { other(parts.other) }
                        if parts.linked.isEmpty && parts.guesses.isEmpty && parts.other.isEmpty && (!scan.query.isEmpty || scan.filter != .all) {
                            Text("Nothing to show here.").font(.dim).foregroundStyle(Theme.dim).frame(maxWidth: .infinity).padding(.top, 40)
                        }
                    }
                }
                .frame(maxWidth: 1100).frame(maxWidth: .infinity)
                .padding(.horizontal, Theme.pagePadding).padding(.top, 14).padding(.bottom, 28)
            }
            if scan.rows.contains(where: { scan.canSelect($0) }) { addBar }
        }
        .sheet(item: $linking) { LinkSheet(row: $0) }
    }

    // MARK: the card at the top

    private var startCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                Image(systemName: "magnifyingglass").font(.system(size: 19, weight: .medium)).foregroundStyle(Theme.accentText)
                    .frame(width: 46, height: 46).background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Look through installed apps").font(.cardTitle).foregroundStyle(Theme.text)
                    Text("ReleaseSync reads the apps in your Applications folders. Well-known apps, and apps that say where they come from, are matched automatically; for the rest you can search GitHub by name.")
                        .font(.dim).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    if scan.isWorking { Button("Cancel") { scan.cancel() }.buttonStyle(SoftButtonStyle()) }
                    Button { Task { await scan.scan() } } label: { Label("Scan now", systemImage: "arrow.clockwise") }.buttonStyle(PrimaryButtonStyle(height: 40)).disabled(scan.isWorking)
                }
                .fixedSize().frame(minHeight: 46)
            }
            if scan.isWorking {
                Group { if let p = scan.progress, p.total > 0 { ProgressView(value: Double(p.done), total: Double(p.total)) } else { ProgressView().progressViewStyle(.linear) } }
                    .tint(Theme.accent).padding(.top, 14)
            }
            if !scan.status.isEmpty { Text(scan.status).font(.dim).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true).padding(.top, 12) }
            ChipFlow(spacing: 8) {
                Button { chooseFolder() } label: { Label("Add a folder to look in…", systemImage: "folder.badge.plus") }.buttonStyle(OutlineButtonStyle()).help("Looks at the apps in it and in the folders inside it")
                ForEach(prefs.scanFolders, id: \.self) { path in
                    HStack(spacing: 4) {
                        Text((path as NSString).abbreviatingWithTildeInPath).font(.system(size: 12)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle).frame(maxWidth: 320)
                        IconButton(symbol: "xmark", help: "Stop looking here", size: 22) { scan.removeFolder(path) }
                    }
                    .fixedSize().padding(.leading, 10).padding(.trailing, 4).frame(height: Theme.buttonHeight).background(Theme.soft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
            }
            .padding(.top, 16)
        }
        .card(padding: EdgeInsets(top: 20, leading: 22, bottom: 20, trailing: 22))
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.prompt = "Look here"; panel.message = "Choose a folder that holds apps"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if !scan.addFolder(url) { toasts.show("ReleaseSync already looks in that folder.", .info) }
        else if scan.lastScan != nil { Task { await scan.scan() } }
    }

    // MARK: the lists

    private func filters(_ counts: [ScanModel.Filter: Int]) -> some View {
        @Bindable var scan = scan
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { SearchBox(prompt: "Search these apps…", text: $scan.query); chips(counts); Spacer(minLength: 0) }
            VStack(alignment: .leading, spacing: 10) { SearchBox(prompt: "Search these apps…", text: $scan.query, width: 300); ChipFlow(spacing: 8) { chips(counts) } }
        }
    }

    private func chips(_ counts: [ScanModel.Filter: Int]) -> some View {
        ForEach(ScanModel.Filter.allCases, id: \.self) { f in Chip(title: f.rawValue, count: counts[f] ?? 0, selected: scan.filter == f) { scan.filter = f }.fixedSize() }
    }

    private func heading(_ title: String, _ count: Int) -> some View { Text("\(title)  ·  \(count)").font(.cardTitle).foregroundStyle(Theme.text) }
    private func linkButton(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.plain).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.accentText)
    }

    @ViewBuilder private func linked(_ rows: [ScanModel.Row]) -> some View {
        if !rows.isEmpty {
            HStack(spacing: 16) {
                heading("Linked to a project", rows.count)
                Spacer()
                if rows.contains(where: { scan.canSelect($0) }) { linkButton("Select all") { scan.selectAll(true) }; linkButton("Select none") { scan.selectAll(false) } }
            }
            .padding(.top, 24).padding(.bottom, 10)
            ForEach(rows) { LinkedRow(row: $0) { linking = $0 }.padding(.bottom, 10) }
        }
    }

    @ViewBuilder private func guesses(_ rows: [ScanModel.Row]) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                heading("Is this the right project?", rows.count)
                Text("These were found by name, and different projects can share a name. Nothing is linked until you say it's right.").font(.faint).foregroundStyle(Theme.faint)
            }
            .padding(.top, 24).padding(.bottom, 10)
            ForEach(rows) { LinkedRow(row: $0) { linking = $0 }.padding(.bottom, 10) }
        }
    }

    private func other(_ rows: [ScanModel.Row]) -> some View {
        @Bindable var prefs = prefs
        return Group {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    heading("Other apps", rows.count)
                    Text("These don't say where they come from. “Find on GitHub” searches by name and shows how confident the match is. Nothing is added until you tick it.")
                        .font(.faint).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button(scan.lookUpAllText) { Task { await scan.lookUpAll() } }.buttonStyle(OutlineButtonStyle()).disabled(!scan.canLookUpAll).fixedSize()
            }
            .padding(.top, 24).padding(.bottom, 12)
            HStack(spacing: 10) {
                Toggle("Hide App Store apps and those of big companies", isOn: $prefs.scanHideUnlikely).toggleStyle(.switch).controlSize(.small).labelsHidden()
                Text("Hide App Store apps and those of big companies").font(.system(size: 13)).foregroundStyle(Theme.text)
            }
            .padding(.bottom, 12)
            ForEach(rows) { OtherRow(row: $0) { linking = $0 }.padding(.bottom, 6) }
        }
    }

    private var addBar: some View {
        let n = scan.selectedCount
        return HStack(spacing: 16) {
            Text("Adding links each app to its project page. Nothing gets reinstalled: ReleaseSync just starts tracking the version you have.")
                // a minimum width: at a very small width the text would wrap a letter per line and ask for a huge window
                .font(.dim).foregroundStyle(Theme.dim).lineLimit(3).frame(minWidth: 220, alignment: .leading)
            Spacer(minLength: 0)
            Button { Task { if await scan.addSelected() > 0 { nav.show(.updates) } } } label: { Label(n == 1 ? "Add 1 app to library" : "Add \(n) apps to library", systemImage: "plus") }
                .buttonStyle(PrimaryButtonStyle(height: 42)).disabled(scan.isWorking || n == 0).fixedSize()
        }
        .padding(.horizontal, Theme.pagePadding).padding(.vertical, 14)
        .background(Theme.surface).overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

/// The apps' own icons, kept once they have been read.
@MainActor
private enum AppIcons {
    private static let cache = NSCache<NSString, NSImage>()
    static func icon(_ path: String) -> NSImage {
        if let hit = cache.object(forKey: path as NSString) { return hit }
        let icon = NSWorkspace.shared.icon(forFile: path)
        cache.setObject(icon, forKey: path as NSString)
        return icon
    }
}

/// An app with its project: one that is linked (with a box to tick), or a guess to confirm.
private struct LinkedRow: View {
    @Environment(ScanModel.self) private var scan
    let row: ScanModel.Row
    let link: (ScanModel.Row) -> Void

    var body: some View {
        let tracked = scan.isTracked(row)
        // what it says about the version goes beside the app, or under it in a narrow window
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                lead(tracked)
                VStack(alignment: .leading, spacing: 3) { HStack(spacing: 6) { name; pills }; project }.frame(minWidth: 0, idealWidth: 330, maxWidth: .infinity, alignment: .leading)
                if row.isGuess { answer } else { version(.trailing).frame(width: 190, alignment: .trailing) }
                RowMenu(row: row, link: link)
            }
            HStack(spacing: 14) {
                lead(tracked)
                VStack(alignment: .leading, spacing: 3) {
                    name
                    ChipFlow { pills }
                    project
                    if row.isGuess { answer.padding(.top, 6) } else { version(.leading).padding(.top, 2) }
                }
                .frame(minWidth: 0, idealWidth: 200, maxWidth: .infinity, alignment: .leading)
                RowMenu(row: row, link: link)
            }
        }
        .card(radius: Theme.rowRadius, padding: EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 12))
        .opacity(tracked ? 0.55 : 1)
        .contextMenu { RowActions(row: row, link: link) }
    }

    @ViewBuilder private func lead(_ tracked: Bool) -> some View {
        if !row.isGuess {
            Toggle("Add \(row.app.name)", isOn: Binding(get: { row.selected && !tracked }, set: { scan.select(row.id, $0) })).toggleStyle(.checkbox).labelsHidden().disabled(!scan.canSelect(row) || scan.isWorking)
        }
        Image(nsImage: AppIcons.icon(row.app.path)).resizable().frame(width: 44, height: 44).accessibilityHidden(true)
    }

    private var name: some View { Text(row.app.name).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1) }

    @ViewBuilder private var pills: some View {
        Pill(text: row.kind?.text ?? "", kind: row.kind == .likely ? .accent : .neutral).fixedSize()
        if let ref = row.ref, ref.source != "github" { Pill(text: RepoLinks.sourceName(ref.source), kind: .accent).fixedSize() }
        if row.app.fromAppStore { Pill(text: "App Store").fixedSize().help("The App Store keeps this copy up to date itself") }
    }

    @ViewBuilder private var project: some View {
        HStack(spacing: 8) {
            if let ref = row.ref { Label("\(ref.owner)/\(ref.repo)", systemImage: "chevron.left.forwardslash.chevron.right").lineLimit(1).truncationMode(.middle) }
            if let stars = row.info?.stars, stars > 0 { Text("★ \(stars.compact)").fixedSize() }
        }
        .font(.system(size: 12)).foregroundStyle(Theme.faint)
        if let d = row.info?.description, !isBlankText(d) { Text(d).font(.dim).foregroundStyle(Theme.dim).lineLimit(1) }
    }

    private func version(_ side: HorizontalAlignment) -> some View {
        let status = scan.statusText(row)
        return VStack(alignment: side, spacing: 3) {
            if !status.text.isEmpty { Text(status.text).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(status.update ? Theme.accentText : Theme.dim).multilineTextAlignment(side == .trailing ? .trailing : .leading) }
            if let v = row.app.version { Text("Installed: \(v)").font(.faint).foregroundStyle(Theme.faint).lineLimit(1) }
        }
    }

    private var answer: some View {
        HStack(spacing: 6) {
            Button("Not this one") { scan.dismiss(row.id) }.buttonStyle(OutlineButtonStyle(height: 32))
            Button("This is it") { Task { await scan.confirm(row.id) } }.buttonStyle(PrimaryButtonStyle(height: 32))
        }
        .fixedSize().disabled(scan.isWorking)
    }
}

private struct RowMenu: View {
    let row: ScanModel.Row
    let link: (ScanModel.Row) -> Void
    var body: some View {
        Menu { RowActions(row: row, link: link) } label: { Image(systemName: "ellipsis").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.dim).frame(width: 28, height: 28).contentShape(Rectangle()) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("More").accessibilityLabel("More for \(row.app.name)")
    }
}

private struct RowActions: View {
    @Environment(ScanModel.self) private var scan
    @Environment(AddModel.self) private var add
    let row: ScanModel.Row
    let link: (ScanModel.Row) -> Void

    var body: some View {
        let busy = row.busy || scan.isWorking
        if let ref = row.ref {
            if !scan.isInLibrary(row) { Button("Look closer before adding…") { Task { await add.open(ref.url, existing: row.app) } }.disabled(busy) }
            if let url = RepoLinks.url(source: ref.source, owner: ref.owner, repo: ref.repo) { Link("Open project page", destination: url) }
            if !scan.isTracked(row) {
                Divider()
                Button("Link to another project…") { link(row) }.disabled(busy)
                if !row.isGuess { Button("Not this project") { scan.dismiss(row.id) }.disabled(busy) }
            }
            Divider()
        }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: row.app.path)]) }
    }
}

/// An app nobody has linked to a project yet.
private struct OtherRow: View {
    @Environment(ScanModel.self) private var scan
    let row: ScanModel.Row
    let link: (ScanModel.Row) -> Void

    var body: some View {
        HStack(spacing: 14) {
            Image(nsImage: AppIcons.icon(row.app.path)).resizable().frame(width: 34, height: 34).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.app.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Text([row.app.version ?? "version unknown", ((row.app.path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath].joined(separator: "   ·   "))
                    .font(.faint).foregroundStyle(Theme.faint).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if let note = row.note { Text(note).font(.faint).foregroundStyle(Theme.faint).multilineTextAlignment(.trailing).lineLimit(2).frame(maxWidth: 200, alignment: .trailing) }
            if row.busy { ProgressView().controlSize(.small) }
            else {
                HStack(spacing: 6) {
                    Button("Link…") { link(row) }.help("Paste the project's address, or pick it from a search")
                    Button("Find on GitHub") { Task { await scan.lookUp(row.id) } }
                }
                .buttonStyle(OutlineButtonStyle(height: 32)).disabled(scan.isWorking).fixedSize()
            }
        }
        .card(radius: 10, padding: EdgeInsets(top: 9, leading: 14, bottom: 9, trailing: 12))
        .contextMenu { RowActions(row: row, link: link) }
    }
}

/// Linking an app by hand: paste its project's address, or search and pick.
struct LinkSheet: View {
    @Environment(ScanModel.self) private var scan
    @Environment(LibraryModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let row: ScanModel.Row
    @State private var text = ""
    @State private var found: [RepoInfo]?
    @State private var problem: String?
    @State private var busy = false
    @FocusState private var focused: Bool

    /// `results` shows a list straight away (for pictures of the screen).
    init(row: ScanModel.Row, results: [RepoInfo]? = nil) { self.row = row; _found = State(initialValue: results) }

    private var isAddress: Bool { RepoRef.parse(text) != nil }
    private var isEmpty: Bool { isBlankText(text) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: AppIcons.icon(row.app.path)).resizable().frame(width: 36, height: 36).accessibilityHidden(true)
                Text("Link \(row.app.name) to its project page").font(.h2).foregroundStyle(Theme.text).lineLimit(2)
            }
            Text("Paste the address of its repository: GitHub, GitLab, Codeberg, or a self-hosted site such as git.example.com/owner/project. Or type a name to search GitHub.")
                .font(.dim).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            TextField("https://… or a name", text: $text).textFieldStyle(.plain).font(.system(size: 13)).focused($focused).onSubmit(go)
                .padding(.horizontal, 12).frame(height: 36).background(Theme.input, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            if let problem { Label(problem, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12.5)).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true) }
            if let found { results(found) }
            HStack(spacing: 10) {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(OutlineButtonStyle()).keyboardShortcut(.cancelAction)
                Button(isAddress || isEmpty ? "Link it" : "Search", action: go).buttonStyle(PrimaryButtonStyle()).disabled(busy || isEmpty)
            }
        }
        .padding(24).frame(width: 520).background(Theme.surface)
        .onAppear { focused = true }
        .onChange(of: text) { _, _ in problem = nil }
    }

    private func results(_ found: [RepoInfo]) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                if found.isEmpty { Text("Nothing matched. Try other words, or paste a link to the project.").font(.dim).foregroundStyle(Theme.dim).padding(.vertical, 10) }
                ForEach(found, id: \.fullName) { r in
                    Button { link { await scan.link(row.id, to: RepoRef(source: r.source, owner: r.ownerLogin, repo: r.name)) } } label: {
                        HStack(spacing: 12) {
                            Avatar(name: r.name, size: 32, url: model.isDemo ? nil : r.avatarUrl.flatMap(URL.init(string:)))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(r.fullName).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                                if let d = r.description, !isBlankText(d) { Text(d).font(.faint).foregroundStyle(Theme.faint).lineLimit(1) }
                            }
                            Spacer(minLength: 8)
                            Text("★ \(r.stars.compact)").font(.system(size: 12)).foregroundStyle(Theme.dim)
                        }
                        .padding(.vertical, 8).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(busy)
                    Divider().overlay(Theme.line.opacity(0.5))
                }
            }
        }
        .frame(height: found.isEmpty ? 40 : min(300, CGFloat(found.count) * 50))
    }

    private func go() {
        guard !busy, !isEmpty else { return }
        if isAddress || text.contains("://") { link { await scan.link(row.id, to: text) } }
        else {
            busy = true; problem = nil
            Task {
                switch await scan.find(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                case .success(let list): found = list
                case .failure(let error): problem = error.message
                }
                busy = false
            }
        }
    }

    private func link(_ work: @escaping () async -> String?) {
        busy = true; problem = nil
        Task { if let p = await work() { problem = p; busy = false } else { dismiss() } }
    }
}
