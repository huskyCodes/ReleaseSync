import AppKit
import ReleaseSyncKit
import SwiftUI
import UniformTypeIdentifiers

struct ImportExportPage: View {
    @Environment(LibraryModel.self) private var model
    @Environment(AddModel.self) private var add
    @Environment(ImportModel.self) private var importer
    @Environment(Toasts.self) private var toasts
    @State private var dropping = false
    @State private var hasToken = true
    @State private var namingGroup = false
    @State private var newGroup = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageHeader(title: "Import & Export", subtitle: "Restore a ReleaseSync backup, add a whole set of project links at once, or back up your library.")
                // side by side when there is room for both, otherwise one above the other
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 440, maximum: .infinity), spacing: 16, alignment: .top)], spacing: 16) {
                    importCard
                    exportCard
                }
            }
            .frame(maxWidth: 1100).frame(maxWidth: .infinity)
            .padding(.horizontal, Theme.pagePadding).padding(.top, 14).padding(.bottom, 32)
        }
        .task { hasToken = await model.hasSecret(SecretTarget.gitHubToken) || model.isDemo }
        .task(id: importer.text) {
            try? await Task.sleep(for: .milliseconds(250))      // wait until the typing pauses
            if !Task.isCancelled { await importer.look() }
        }
        .alert("New group", isPresented: $namingGroup) {
            TextField("Name", text: $newGroup)
            Button("Use it") { importer.group = newGroup.trimmingCharacters(in: .whitespacesAndNewlines) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The imported apps go into it.") }
    }

    private func cardTitle(_ title: String, _ symbol: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.accentText).frame(width: 38, height: 38)
                .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            Text(title).font(.h2).foregroundStyle(Theme.text)
        }
    }

    // MARK: import

    private var importCard: some View {
        @Bindable var importer = importer
        return VStack(alignment: .leading, spacing: 0) {
            cardTitle("Import apps", "square.and.arrow.down")
            dropZone.padding(.top, 18)
            Text("OR PASTE LINKS").font(.label).foregroundStyle(Theme.faint).padding(.top, 18).padding(.bottom, 8)
            editor
            if let found = importer.found { preview(found).padding(.top, 12) }

            option("Put imported apps in", "Leave on automatic to keep their original groups") { SortMenu(choices: groups, selection: groupChoice, help: "Group for the imported apps", width: 190) }.padding(.top, 18)
            option("Already installed on this Mac", "Find the ones you have and track those copies, so they aren't installed again") {
                Toggle("Already installed on this Mac", isOn: Binding(get: { importer.matchInstalled || importer.installAfter }, set: { importer.matchInstalled = $0 })).toggleStyle(.switch).labelsHidden().disabled(importer.installAfter)
            }.padding(.top, 16)
            option("Install everything after importing", "Downloads and installs the others one after another") {
                Toggle("Install everything after importing", isOn: $importer.installAfter).toggleStyle(.switch).labelsHidden()
            }.padding(.top, 14)

            Button { Task { await importer.run() } } label: { Label("Import", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity) }
                .buttonStyle(PrimaryButtonStyle(height: 42)).disabled(importer.isWorking || isBlankText(importer.text)).padding(.top, 22)
            if importer.isWorking { progress.padding(.top, 14) }
            else if !importer.status.isEmpty { Text(importer.status).font(.dim).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true).padding(.top, 12) }
            if !hasToken {
                Text("Tip: without a GitHub token, GitHub allows about 60 requests an hour. Each imported app uses two, so with a big list some details arrive later. A token (Settings, GitHub) is optional and raises that limit.")
                    .font(.faint).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.soft, in: RoundedRectangle(cornerRadius: 9, style: .continuous)).padding(.top, 16)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).card(padding: EdgeInsets(top: 24, leading: 24, bottom: 24, trailing: 24))
        .onDrop(of: [.fileURL, .url, .plainText], isTargeted: $dropping, perform: drop)
    }

    private var dropZone: some View {
        Button(action: chooseFile) {
            VStack(spacing: 2) {
                Image(systemName: "doc.badge.arrow.up").font(.system(size: 24)).foregroundStyle(Theme.accentText).padding(.bottom, 8)
                Text("Drop a ReleaseSync backup or a list of links").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).multilineTextAlignment(.center)
                Text("or click to browse files (.json, .txt)").font(.faint).foregroundStyle(Theme.faint)
            }
            .padding(.horizontal, 20).padding(.vertical, 24).frame(maxWidth: .infinity)
            .background(dropping ? Theme.accentSoft : Theme.input, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(dropping ? Theme.accent : Theme.faint, style: StrokeStyle(lineWidth: 1.5, dash: [4, 4])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(importer.isWorking)
    }

    private var editor: some View {
        @Bindable var importer = importer
        return TextEditor(text: $importer.text).font(.system(size: 12.5, design: .monospaced)).scrollContentBackground(.hidden).frame(height: 120)
            .padding(8)
            .overlay(alignment: .topLeading) {
                if importer.text.isEmpty { Text(verbatim: "https://github.com/owner/repo\nowner/another-repo").font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Theme.faint).padding(.leading, 13).padding(.top, 8).allowsHitTesting(false) }
            }
            .background(Theme.input, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            .accessibilityLabel("Links to import").disabled(importer.isWorking)
    }

    /// What was found, before anything is imported.
    private func preview(_ f: ImportModel.Found) -> some View {
        let all = f.fresh.count + f.already
        var parts = ["\(all) project\(all == 1 ? "" : "s") found"]
        if f.already > 0 { parts.append("\(f.already) already in your library") }
        if f.skipped > 0 { parts.append("\(f.skipped) skipped (no project link)") }
        return VStack(alignment: .leading, spacing: 8) {
            Label(all == 0 && f.skipped == 0 ? "No project links were found in that." : parts.joined(separator: "  ·  "), systemImage: f.fresh.isEmpty ? "info.circle" : "checkmark.circle.fill")
                .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(f.fresh.isEmpty ? Theme.dim : Theme.success).fixedSize(horizontal: false, vertical: true)
            if !f.fresh.isEmpty {
                ChipFlow { ForEach(f.fresh.prefix(8), id: \.key) { Pill(text: $0.repo.count > 34 ? $0.repo.prefix(33) + "…" : $0.repo) }; if f.fresh.count > 8 { Pill(text: "and \(f.fresh.count - 8) more") } }
            }
        }
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 8) {
            if importer.step == nil, let p = model.checkProgress, p.total > 0 { ProgressView(value: Double(min(p.done, p.total)), total: Double(p.total)) } else { ProgressView().progressViewStyle(.linear) }
            Text(importer.step ?? model.checkProgress.map { "Getting their latest releases…  \($0.done)/\($0.total)" } ?? add.importStatus).font(.dim).foregroundStyle(Theme.dim).lineLimit(1)
        }
        .tint(Theme.accent)
    }

    private func option<Control: View>(_ title: String, _ detail: String, @ViewBuilder _ control: () -> Control) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                Text(detail).font(.faint).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            control()
        }
    }

    private static let newGroupChoice = "\u{1}new"
    private var groups: [(name: String, key: String)] {
        var names = model.customGroups.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        if !importer.group.isEmpty, !names.contains(importer.group) { names.append(importer.group) }
        return [("Automatic (by type)", "")] + names.map { ($0, $0) } + [("New group…", Self.newGroupChoice)]
    }
    private var groupChoice: Binding<String> {
        Binding(get: { importer.group }, set: { if $0 == Self.newGroupChoice { newGroup = ""; namingGroup = true } else { importer.group = $0 } })
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.title = "Import apps"
        panel.allowedContentTypes = [.json, .text, .commaSeparatedText]      // .text takes .txt and .md
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await importer.load(url) }
    }

    /// A file is opened; a dragged link or piece of text goes into the box.
    private func drop(_ items: [NSItemProvider]) -> Bool {
        guard !importer.isWorking, let item = items.first else { return false }
        if item.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            _ = item.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in if url.isFileURL { await importer.load(url) } else { append(url.absoluteString) } }
            }
            return true
        }
        _ = item.loadObject(ofClass: String.self) { text, _ in if let text { Task { @MainActor in append(text) } } }
        return true
    }

    private func append(_ s: String) { importer.text = isBlankText(importer.text) ? s : importer.text + "\n" + s }

    // MARK: export

    private var exportCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            cardTitle("Export your library", "square.and.arrow.up")
            Text("Save a backup of everything you track, with groups and pre-release preferences included, or share a plain list of links.")
                .font(.dim).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true).padding(.vertical, 16)
            VStack(spacing: 10) {
                exportButton("Export as ReleaseSync backup (.json)", "externaldrive") { save(name: "releasesync-library.json", type: .json, what: "apps", content: Importer.exportJSON(model.apps)) }
                exportButton("Export as link list (.txt)", "list.bullet") { save(name: "releasesync-links.txt", type: .plainText, what: "links", content: Importer.exportLinks(model.apps)) }
                exportButton("Copy all links to clipboard", "doc.on.doc") {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(Importer.exportLinks(model.apps), forType: .string)
                    toasts.show("Copied \(model.apps.count) links to the clipboard", .success)
                }
            }
            Text("WHAT CAN BE IMPORTED").font(.label).foregroundStyle(Theme.faint).padding(.top, 28).padding(.bottom, 10)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(["ReleaseSync backups (made with Export on this page, on Windows or the Mac)", "Any text with GitHub, GitLab or Codeberg links", "Plain owner/repo lines"], id: \.self) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.success)
                        Text(line).font(.dim).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).card(padding: EdgeInsets(top: 24, leading: 24, bottom: 24, trailing: 24))
    }

    private func exportButton(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button { if model.apps.isEmpty { toasts.show("Your library is empty", .info) } else { action() } } label: {
            HStack(spacing: 12) { Image(systemName: symbol).frame(width: 18); Text(title); Spacer(minLength: 0) }.frame(height: 42)
        }
        .buttonStyle(SoftButtonStyle())
    }

    private func save(name: String, type: UTType, what: String, content: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [type]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try Data(content.utf8).write(to: url, options: .atomic); toasts.show("Exported \(model.apps.count) \(what)", .success) }
        catch { toasts.show("Export failed: \(error.localizedDescription)", .error) }
    }
}
