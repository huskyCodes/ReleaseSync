import AppKit
import ReleaseSyncKit
import SwiftUI

/// The window for adding a project (the Windows `AddDialog`): what it is, which version and file, where it goes, and whether it is on this Mac already.
struct AddSheet: View {
    @Environment(AddModel.self) private var add
    @Environment(LibraryModel.self) private var model
    @Environment(DiscoverModel.self) private var discover
    @Environment(ViewPrefs.self) private var prefs
    @Environment(InstallModel.self) private var install

    /// How tall the part that scrolls may get (the screenshots show all of it).
    var maxHeight: CGFloat = 520

    private static let width: CGFloat = 580

    private var preview: AddModel.Preview? { if case .preview(let p) = add.stage { return p }; return nil }

    var body: some View {
        ProjectWindow(width: Self.width, maxHeight: maxHeight, close: { add.close() }) {
            Text(preview?.inLibrary == true ? "Already in your library" : "Add to library").font(.h2).foregroundStyle(Theme.text)
        } content: {
            switch add.stage {
            case .closed: EmptyView()
            case .loading(let text):
                HStack(spacing: 12) { ProgressView().controlSize(.small); Text(text).font(.dim).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true) }.padding(.vertical, 30)
            case .failed(let text):
                LookupProblem(text: text, limit: add.limitReached, hasToken: discover.hasToken) { Task { await add.retry() } }
                if add.canAddAnyway { Text("You can also add it without looking it up. Its details fill in at the next check.").font(.dim).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true) }
            case .preview(let p):
                project(p)
                if p.inLibrary { inLibrary(p) } else { choices(p) }
            }
        } footer: { footer }
    }

    // MARK: the project

    private func project(_ p: AddModel.Preview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 14) {
                Avatar(name: p.info.name, size: 48, url: model.isDemo ? nil : p.info.avatarUrl.flatMap(URL.init(string:)))
                VStack(alignment: .leading, spacing: 3) {
                    Text(p.info.name).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    HStack(spacing: 8) {
                        Text(p.info.source == "github" ? p.info.fullName : "\(p.info.fullName) · \(RepoLinks.sourceName(p.info.source))").font(.faint).foregroundStyle(Theme.faint).lineLimit(1)
                        if p.info.source == "github" {
                            Button("More from this developer") { discover.showOwner(source: p.info.source, login: p.info.ownerLogin) }.buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accentText).fixedSize()
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            if !isBlankText(p.info.description) { Text(p.info.description!).font(.dim).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 8) {
                if let latest = p.latest { Pill(text: latest.tag, kind: .accent).help("The latest release") }
                Pill(text: Categorizer.categorize(name: p.info.name, description: p.info.description, topics: p.info.topics, language: p.info.language))
                if p.info.stars > 0 {
                    HStack(spacing: 5) { Image(systemName: "star.fill").font(.system(size: 11)).foregroundStyle(Theme.warn); Text(p.info.stars.compact).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).card(radius: 12)
    }

    // MARK: already in the library

    @ViewBuilder private func inLibrary(_ p: AddModel.Preview) -> some View {
        if let record = install.records[p.key] { tick("It's in your library, and version \(record.version) is installed on this Mac.") }
        else if let copy = add.copy {
            tick("It's in your library. This copy on your Mac isn't linked to it yet. Link it, and ReleaseSync tells you when a newer version comes out.")
            copyCard(copy, p)
        } else { tick("It's in your library. Open it there to install it or change how it is followed.") }
    }

    private func tick(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
            Text(text).font(.system(size: 13)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: choices

    @ViewBuilder private func choices(_ p: AddModel.Preview) -> some View {
        @Bindable var add = add
        if add.copy != nil { haveCard(p) }
        if !add.hints.isEmpty { HintsList(hints: add.hints) }
        if p.releases.isEmpty { noReleases }
        else if p.chosen == nil && !add.haveIt {
            warning("This release has nothing that ReleaseSync can install on a Mac (.dmg, .pkg or .zip). You can still add it, and you'll see when that changes.")
        }
        if !p.releases.isEmpty && !add.haveIt { versionAndFile(p) }
        VStack(alignment: .leading, spacing: 8) {
            PartHeading("GROUP")
            SortMenu(choices: groups, selection: $add.group, help: "The group it goes in", width: nil)
        }
        if add.canInstall(p) { location }
        if add.copy == nil { haveCard(p) }
        VStack(spacing: 0) {
            if !p.releases.isEmpty || p.includePrereleases {
                SwitchRow(title: "Include pre-releases", detail: p.releases.allSatisfy(\.prerelease) && !p.releases.isEmpty ? "This project has only published pre-releases so far." : "Also track beta and nightly builds.",
                          isOn: Binding(get: { p.includePrereleases }, set: { add.setIncludePrereleases($0) }))
            }
            if p.chosen != nil && !add.haveIt { SwitchRow(title: "Install after adding", detail: "Download and install this release right away.", isOn: $add.installNow) }
        }
    }

    private func warning(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 13)).foregroundStyle(Theme.warn).padding(.top, 1)
            Text(text).font(.system(size: 12.5)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14).padding(.vertical, 11).frame(maxWidth: .infinity, alignment: .leading).background(Theme.warnSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder private var noReleases: some View {
        @Bindable var add = add
        warning("No releases to choose from yet. You can add it anyway, or follow its source code.")
        if !add.haveIt {
            SwitchRow(title: "Follow its source code", detail: "Tells you when the code on its main branch changes. It downloads code, not an app you can open.", isOn: $add.followSource)
        }
    }

    private var groups: [(name: String, key: String)] {
        let own = model.customGroups.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        let types = prefs.autoGroups ? Categorizer.allCategories.filter { !own.contains($0) } : []
        return [(prefs.autoGroups ? "Automatic (by type)" : "No group", "")] + (own + types).map { ($0, $0) }
    }

    private func versionLabel(_ r: ReleaseInfo, _ p: AddModel.Preview) -> String {
        r.tag + (r.prerelease ? "   pre-release" : "") + (r.tag == p.latest?.tag ? "   latest" : "") + (r.publishedAt.map { "   ·   " + $0.friendlyAgo } ?? "")
    }

    private func fileLabel(_ a: AssetInfo) -> String { a.name + (a.size > 0 ? "   ·   " + Fmt.size(a.size) : "") }

    private func versionAndFile(_ p: AddModel.Preview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            PartHeading("VERSION AND FILE")
            SortMenu(choices: p.releases.prefix(15).map { (versionLabel($0, p), $0.tag) }, selection: Binding(get: { p.release?.tag ?? "" }, set: { add.chooseVersion($0) }), help: "Version", width: nil)
            if let body = p.release?.body, !isBlankText(body) {
                ScrollView {
                    Text(Fmt.stripMarkdown(body)).font(.system(size: 12)).foregroundStyle(Theme.dim).lineSpacing(2).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }
                .frame(height: 110).background(Theme.soft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            if let best = p.automatic {
                SortMenu(choices: [("Automatic (best match for this Mac):  " + best.name, "")] + p.choices.map { (fileLabel($0), $0.name) },
                         selection: Binding(get: { p.asset?.name ?? "" }, set: { name in add.choose(p.choices.first { $0.name == name }) }), help: "File", width: nil)
                HStack(spacing: 12) {
                    Button { Task { await add.downloadOnly() } } label: { Label("Download file only", systemImage: "arrow.down.to.line") }.buttonStyle(OutlineButtonStyle(height: 30)).help("Puts the file in your Downloads folder without installing or adding anything")
                    if let c = p.chosen, c.size > 0 { Text(Fmt.size(c.size)).font(.faint).foregroundStyle(Theme.faint) }
                }
            } else { Text("No Mac file found in this version.").font(.faint).foregroundStyle(Theme.faint) }
            Text(p.tag == nil ? "The newest release is selected. Pick an older one to start from a specific version." : "An older version is selected. ReleaseSync will offer the newer ones as updates.").font(.faint).foregroundStyle(Theme.faint)
        }
    }

    private var location: some View {
        VStack(alignment: .leading, spacing: 8) {
            PartHeading("INSTALL LOCATION")
            VStack(alignment: .leading, spacing: 10) {
                Text(add.folder.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "Default: " + (prefs.installFolder.isEmpty ? "Applications" : (prefs.installFolder as NSString).abbreviatingWithTildeInPath))
                    .font(.system(size: 13)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 8) {
                    Button { chooseFolder() } label: { Label("Choose a folder…", systemImage: "folder") }.buttonStyle(OutlineButtonStyle(height: 30))
                    if add.folder != nil { Button("Use the default") { add.folder = nil }.buttonStyle(OutlineButtonStyle(height: 30)) }
                }
                Text("The app is put in this folder, and its updates go to the same place. Installer packages (.pkg) choose their own place.").font(.faint).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading).card(radius: 12, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
        }
    }

    // MARK: the copy already on this Mac

    private func haveCard(_ p: AddModel.Preview) -> some View {
        @Bindable var add = add
        return VStack(alignment: .leading, spacing: 8) {
            PartHeading(add.copy != nil ? "ALREADY ON THIS MAC" : "ALREADY ON THIS MAC?")
            VStack(alignment: .leading, spacing: 10) {
                SwitchRow(title: "I already have this", detail: "Don't download it again. Just track it and tell me when a newer version comes out.", isOn: $add.haveIt)
                if let copy = add.copy { copyCard(copy, p) }
                else if add.haveIt {
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Where it is").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                            Text("Show ReleaseSync the app, and it reads the version by itself and can update it.").font(.faint).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Button("Locate…") { locate() }.buttonStyle(OutlineButtonStyle(height: 32))
                    }
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Or the version you have").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                            Text("Leave blank if it's the latest. ReleaseSync will assume so and only offer newer releases.").font(.faint).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        TextField("e.g. 1.2.3", text: $add.haveVersion).textFieldStyle(.plain).font(.system(size: 13)).padding(.horizontal, 12).frame(width: 140, height: 34)
                            .background(Theme.input, in: RoundedRectangle(cornerRadius: 9, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).card(radius: 12, padding: EdgeInsets(top: 6, leading: 16, bottom: 12, trailing: 16))
        }
    }

    private func copyCard(_ copy: ScannedApp, _ p: AddModel.Preview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: copy.path)).resizable().frame(width: 34, height: 34).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(copy.name + (copy.version.map { "  \($0)" } ?? "")).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    Text((copy.path as NSString).abbreviatingWithTildeInPath).font(.faint).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle).help(copy.path)
                }
                Spacer(minLength: 8)
                if let text = standing(copy, p) { Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.success).lineLimit(1).fixedSize() }
            }
            HStack(spacing: 8) {
                if add.copyWasFound { Button("That isn't it") { add.dismissCopy() }.buttonStyle(OutlineButtonStyle(height: 28)).help("Add the project without linking it to this app") }
                Button("Choose another app…") { locate() }.buttonStyle(OutlineButtonStyle(height: 28))
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Theme.successSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .opacity(add.haveIt || p.inLibrary ? 1 : 0.55)
    }

    /// How the copy compares with the latest release, when both versions are known.
    private func standing(_ copy: ScannedApp, _ p: AddModel.Preview) -> String? {
        guard let have = copy.version, let latest = p.latest?.tag else { return nil }
        return VersionUtil.isNewer(latest, than: VersionUtil.matchTag(have, in: p.releases.map(\.tag)) ?? have) ? "\(latest) is available" : "Up to date"
    }

    private func locate() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]; panel.allowsMultipleSelection = false; panel.directoryURL = URL(fileURLWithPath: "/Applications"); panel.prompt = "Use this app"
        if panel.runModal() == .OK, let url = panel.url { Task { await add.useCopy(at: url) } }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true; panel.allowsMultipleSelection = false; panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { add.folder = url }
    }

    // MARK: buttons

    @ViewBuilder private var footer: some View {
        if let p = preview {
            if p.inLibrary {
                Spacer()
                Button("Close") { add.close() }.buttonStyle(OutlineButtonStyle()).keyboardShortcut(.cancelAction)
                if add.copy != nil && install.records[p.key] == nil {
                    Button("Open in library") { add.openInLibrary() }.buttonStyle(OutlineButtonStyle())
                    Button("Link this copy") { Task { await add.keepCopyForLibraryApp() } }.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                } else { Button("Open in library") { add.openInLibrary() }.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction) }
            } else {
                let saved = model.tryLater.contains { $0.key == p.key }
                Button { Task { await add.toggleTryLater(p.info) } } label: { Label(saved ? "On your try-later list" : "Try later", systemImage: saved ? "bookmark.fill" : "bookmark") }.buttonStyle(OutlineButtonStyle())
                Spacer()
                Button("Cancel") { add.close() }.buttonStyle(OutlineButtonStyle()).keyboardShortcut(.cancelAction)
                Button(mainButton(p)) { Task { await add.add() } }.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
            }
        } else {
            Spacer()
            Button("Close") { add.close() }.buttonStyle(OutlineButtonStyle()).keyboardShortcut(.cancelAction)
            if case .failed = add.stage, add.canAddAnyway { Button("Add it anyway") { Task { await add.addAnyway() } }.buttonStyle(OutlineButtonStyle()) }
        }
    }

    private func mainButton(_ p: AddModel.Preview) -> String {
        guard add.installNow && add.canInstall(p) else { return add.haveIt ? "Add and keep my copy" : "Add to library" }
        return p.tag.map { "Add & install \($0)" } ?? "Add & install"
    }
}
