import AppKit
import ReleaseSyncKit
import SwiftUI

/// The panel that slides in from the right with an app's details, part by part in the order of the Windows `DetailDrawer`.
struct DetailDrawer: View {
    @Environment(LibraryModel.self) private var model
    @Environment(InstallModel.self) private var install
    @Environment(AppActions.self) private var actions
    @Environment(ViewPrefs.self) private var prefs
    /// Moves on when the install folder changes, so the words about it are read again.
    @State private var folderChanges = 0
    let opened: SyncApp
    let close: () -> Void

    init(app: SyncApp, close: @escaping () -> Void) { self.opened = app; self.close = close }

    /// The app as it is now (the panel keeps showing it after a change is saved).
    private var app: SyncApp { model.apps.first { $0.key == opened.key } ?? opened }

    var body: some View {
        let app = app, facts = actions.facts(app)
        VStack(spacing: 0) {
            header(app, facts).padding(.top, 22).padding(.leading, 24).padding(.trailing, 16).padding(.bottom, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    actionRow(app, facts).padding(.bottom, 18)
                    remarks(app, facts)
                    version(app, facts)
                    onDevices
                    releases(app, facts)
                    organize(app)
                    options(app, facts)
                    notesAndTags(app)
                    ending(app, facts)
                }
                .padding(.horizontal, 24).padding(.bottom, 28)
                .id(app.key)
            }
        }
    }

    private func change(_ what: @escaping (inout SyncDoc, Timestamp) -> Bool) { Task { await actions.change(what) } }

    // MARK: header

    private func header(_ app: SyncApp, _ facts: ReleaseFacts) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Avatar(name: app.title, size: 58, url: facts.avatarURL(allowed: !model.isDemo))
            VStack(alignment: .leading, spacing: 3) {
                Text(app.title).font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(2)
                if app.url != nil {
                    Button { actions.openPage(app) } label: {
                        HStack(spacing: 6) { Text(app.fullName).font(.system(size: 12.5, weight: .regular)).lineLimit(1).truncationMode(.middle); Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold)) }
                    }
                    .buttonStyle(LinkStyle()).help("Open on \(RepoLinks.sourceName(app.source))")
                } else {
                    Text(app.fullName).font(.system(size: 12.5)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle)
                }
                if actions.showDetails != nil || (actions.showDeveloper != nil && app.source == "github") {
                    HStack(spacing: 16) {
                        if let show = actions.showDeveloper, app.source == "github" { Button { show(app) } label: { Text("More from this developer").fixedSize() }.buttonStyle(LinkStyle()) }
                        if let show = actions.showDetails { Button { show(app) } label: { Text("Details").fixedSize() }.buttonStyle(LinkStyle()) }
                    }
                    .padding(.top, 3)
                }
                HStack(spacing: 8) {
                    Pill(text: facts.statusText, kind: facts.statusKind, dot: true)
                    if app.source != "github" { Pill(text: RepoLinks.sourceName(app.source)) }
                    if facts.stars > 0 {
                        HStack(spacing: 4) {
                            Image(systemName: "star.fill").font(.system(size: 11)).foregroundStyle(Theme.warn)
                            Text(facts.stars.compact).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text)
                        }
                        .padding(.leading, 4).accessibilityElement(children: .ignore).accessibilityLabel("\(facts.stars) stars")
                    }
                }
                .padding(.top, 7)
            }
            .layoutPriority(1)          // names are only cut short when they really don't fit
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                MoreButton(app: app, size: 34, offersDetails: false)
                IconButton(symbol: "xmark", help: "Close (Esc)", action: close)
            }
        }
    }

    // MARK: what can be done now

    @ViewBuilder private func actionRow(_ app: SyncApp, _ facts: ReleaseFacts) -> some View {
        if let progress = install.progress(for: app.key) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    if let f = progress.fraction { ProgressView(value: min(max(f, 0), 1)) } else { ProgressView().progressViewStyle(.linear) }
                    Button("Cancel") { install.cancel(app) }.buttonStyle(SoftButtonStyle())
                }
                .tint(Theme.accent)
                Text(progress.text).font(.faint).foregroundStyle(Theme.faint).lineLimit(2)
            }
        } else {
            let checking = actions.checking.contains(app.key)
            ChipFlow(spacing: 8) {
                if facts.actionText != nil { AppActionButton(app: app, facts: facts, height: 38) }
                if facts.isInstalled && install.canOpen(app) { Button(facts.openText) { actions.open(app) }.buttonStyle(OutlineButtonStyle(height: 38)) }
                if facts.hasUpdate { Button("Skip this version") { Task { await actions.toggleSkip(app) } }.buttonStyle(OutlineButtonStyle(height: 38)).help("Skip \(facts.latestTag). A newer one will still be offered.") }
                if facts.isSkipped { Button("Stop skipping") { Task { await actions.toggleSkip(app) } }.buttonStyle(OutlineButtonStyle(height: 38)) }
                if !facts.hasUpdate && actions.canReinstall(app) { Button(facts.againText) { actions.askReinstall(app) }.buttonStyle(OutlineButtonStyle(height: 38)) }
                Button { Task { await actions.check(app) } } label: {
                    HStack(spacing: 8) {
                        if checking { ProgressView().controlSize(.mini) } else { Image(systemName: "arrow.clockwise").font(.system(size: 12, weight: .medium)) }
                        Text(checking ? "Checking…" : "Check now")
                    }
                }
                .buttonStyle(OutlineButtonStyle(height: 38)).disabled(checking).help("Check this app for updates")
            }
        }
    }

    @ViewBuilder private func remarks(_ app: SyncApp, _ facts: ReleaseFacts) -> some View {
        if app.trackSource { DrawerNote(text: facts.sourceWords(folder: install.customFolder(for: app.key)), symbol: "chevron.left.forwardslash.chevron.right") }
        if let d = facts.description { Text(d).font(.system(size: 13)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).padding(.bottom, 18) }
        if let error = facts.error {
            DrawerNote(text: error, symbol: "exclamationmark.triangle.fill", isProblem: true) {
                // a project that moved, or one with no releases at all: the fix is one click away
                if facts.info?.repoMissing == true { Button("Change repository…") { actions.changeRepository(app) }.buttonStyle(SoftButtonStyle()) }
                if facts.couldFollowSource { Button("Follow source code instead") { Task { await actions.toggleSource(app) } }.buttonStyle(SoftButtonStyle()).disabled(actions.checking.contains(app.key)) }
            }
        }
        if let why = facts.noInstallableFileText { DrawerNote(text: why) }
    }

    // MARK: versions

    @ViewBuilder private func version(_ app: SyncApp, _ facts: ReleaseFacts) -> some View {
        DrawerLabel("VERSION").padding(.bottom, 8)
        VStack(spacing: 0) {
            row("Installed", facts.isInstalled ? facts.installed! : "Not installed")
            row(facts.latestWord, facts.hasRelease ? facts.latestTag + (facts.info?.latestPrerelease == true ? "  (pre-release)" : "") : "None")
            row(facts.releasedWord, facts.info?.latestPublished?.friendlyAgo ?? "Unknown")
            row("Last checked", facts.info?.lastChecked?.friendlyAgo ?? "Never", last: true)
        }
        .card(padding: EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        if facts.isInstalled, let record = install.records[app.key], let words = Self.origin(record) {
            Text(words).font(.faint).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).padding(.top, 8)
        }
        Spacer().frame(height: 22)
        if facts.versionUnrecognized && !app.trackSource {      // source code is never "one of its releases"
            DrawerNote(text: facts.unrecognizedWords) { Button("Mark as installed (\(facts.latestTag))") { Task { await actions.markInstalled(app) } }.buttonStyle(SoftButtonStyle()).disabled(actions.isBusy(app)) }
        }
    }

    /// Where the installed copy came from and what checking it showed.
    static func origin(_ record: InstallRecord) -> String? {
        if record.assetName.isEmpty { return nil }
        if record.assetName.hasPrefix("(") { return "It was already on this Mac when ReleaseSync started keeping it up to date." }
        var checks: [String] = []
        if let signer = record.signer, !signer.isEmpty { checks.append("signed by \(signer)") }
        if record.notarized == true { checks.append("notarized by Apple") }
        return "Installed from \(record.assetName)" + (checks.isEmpty ? "." : ", " + checks.joined(separator: " and ") + ".")
    }

    /// Where this app is installed on the person's other devices, as those devices report it.
    @ViewBuilder private var onDevices: some View {
        let installs = DeviceInventory.installs(of: app.key, on: model.devices, peers: model.peers)
        if !installs.isEmpty {
            DrawerLabel("ON YOUR DEVICES").padding(.bottom, 8)
            VStack(spacing: 0) {
                ForEach(Array(installs.enumerated()), id: \.element.id) { i, item in
                    VStack(spacing: 0) {
                        HStack(spacing: 10) {
                            StatusLight(on: item.online)
                            Text(item.device.name.isEmpty ? "Unnamed device" : item.device.name).font(.dim).foregroundStyle(Theme.dim)
                            Spacer(minLength: 12)
                            if item.install.hasUpdate, let latest = item.install.latest { Pill(text: "Update to \(latest)", kind: .warn) }
                            Text(item.install.version.isEmpty ? "Installed" : item.install.version).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                        }
                        .padding(.vertical, 9)
                        if i < installs.count - 1 { Divider().overlay(Theme.line.opacity(0.6)) }
                    }
                }
            }
            .card(padding: EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16)).padding(.bottom, 22)
        }
    }

    @ViewBuilder private func releases(_ app: SyncApp, _ facts: ReleaseFacts) -> some View {
        if facts.hasRelease {
            HStack {
                DrawerLabel(facts.notesTitle)
                Spacer()
                if let page = actions.releasesPage(app) { Button(facts.pageText) { actions.openLink(page) }.buttonStyle(LinkStyle()) }
            }
            .padding(.bottom, 8)
            ScrollView {
                Text(facts.notesBody).font(.system(size: 12.5)).foregroundStyle(Theme.dim).lineSpacing(4).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 14)
            }
            .frame(maxHeight: 260).fixedSize(horizontal: false, vertical: true)
            .card(padding: EdgeInsets()).padding(.bottom, 22)
        }
        DrawerLabel("ALL VERSIONS").padding(.bottom, 8)
        ReleasePicker(facts: facts).card(padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)).padding(.bottom, 22)
        if facts.hasRelease && !app.trackSource { download(app, facts) }
    }

    /// Which file updates use. A chosen one is remembered as a pattern, so it also matches later versions.
    @ViewBuilder private func download(_ app: SyncApp, _ facts: ReleaseFacts) -> some View {
        let files = MacAssets.choices(facts.info?.assets), automatic = ""
        let chosen = isBlankText(app.assetPattern) ? automatic : facts.macAsset?.name ?? automatic
        DrawerLabel("DOWNLOAD").padding(.bottom, 8)
        SortMenu(choices: [("Automatic (recommended)", automatic)] + files.map { (ReleasePick.label($0), $0.name) },
                 selection: Binding(get: { chosen }, set: { name in
                     let pattern = name.isEmpty ? nil : AddModel.assetPattern(for: name)
                     change { LibraryEdits.setAssetPattern(app.key, pattern, in: &$0, now: $1) }
                 }), help: "The file to install", width: nil)
        (Text("Will install: ") + Text(facts.macAsset?.name ?? "No compatible Mac file found").fontWeight(.semibold))
            .font(.faint).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).padding(.top, 8).padding(.bottom, 22)
    }

    // MARK: organizing and options

    @ViewBuilder private func organize(_ app: SyncApp) -> some View {
        DrawerLabel("ORGANIZE").padding(.bottom, 8)
        HStack(spacing: 8) {
            SortMenu(choices: groupChoices(app), selection: Binding(get: { app.group ?? "" }, set: { name in Task { await actions.moveToGroup(app, name) } }), help: "Group", width: nil)
            Button("New group") { actions.askNewGroup(for: app) }.buttonStyle(OutlineButtonStyle(height: 36)).fixedSize()
            StarButton(app: app, size: 36)
        }
        SavedField(hint: "Name to show instead of \(app.repo)", saved: app.displayName ?? "") { name in change { LibraryEdits.setDisplayName(app.key, name, in: &$0, now: $1) } }
            .padding(.top, 8).padding(.bottom, 22)
    }

    /// The groups to choose from, always with the one the app is in (it may be a type that automatic groups no longer show).
    private func groupChoices(_ app: SyncApp) -> [(name: String, key: String)] {
        let all = actions.groupChoices.map { (name: $0.title, key: $0.name) }
        guard let group = app.group, !all.contains(where: { $0.key == group }) else { return all }
        return all + [(group, group)]
    }

    @ViewBuilder private func options(_ app: SyncApp, _ facts: ReleaseFacts) -> some View {
        DrawerLabel("OPTIONS").padding(.bottom, 2)
        if !app.trackSource { option("Include pre-releases", "Track beta and nightly builds too.", app.includePrereleases) { on in Task { await actions.setPrereleases(app, on) } } }      // source code has none
        option("Ignore updates", "Keep this app at its current version.", app.ignoreUpdates) { on in change { LibraryEdits.setIgnoreUpdates(app.key, on, in: &$0, now: $1) } }
        option("Update automatically", "Install new versions as soon as they appear.", app.autoUpdate) { on in change { LibraryEdits.setAutoUpdate(app.key, on, in: &$0, now: $1) } }
        if !app.trackSource {
            option("Trust it unsigned", "Don't ask before installing this app when it isn't signed or notarized.", app.trustUnsigned) { on in change { LibraryEdits.setTrustUnsigned(app.key, on, in: &$0, now: $1) } }
        }
        let folder = install.customFolder(for: app.key)
        VStack(alignment: .leading, spacing: 0) {
            heading("Install folder", "Used the next time it's installed. The copy that's installed now isn't moved.")
            Text(folder.map(AppActions.short) ?? defaultFolder(app)).font(.system(size: 12.5)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).padding(.bottom, 8)
            HStack(spacing: 8) {
                Button("Choose a folder…") { Task { await actions.chooseInstallFolder(app); folderChanges += 1 } }.buttonStyle(SoftButtonStyle())
                if folder != nil { Button("Use the default") { actions.resetInstallFolder(app); folderChanges += 1 }.buttonStyle(OutlineButtonStyle()) }
            }
        }
        .padding(.top, 14)
        .id(folderChanges)
        let backups = install.backups(for: app)
        if !backups.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                heading("Backups", "Copies ReleaseSync kept when it replaced this app. Restoring puts the saved one back.")
                BackupList(backups: backups, restore: { actions.askRestore($0, of: app) }, openFolder: { NSWorkspace.shared.open($0) })
            }
            .padding(.top, 18)
        }
    }

    private func defaultFolder(_ app: SyncApp) -> String {
        if app.trackSource { return "Default: its own folder for source code" }
        return prefs.installFolder.isEmpty ? "Default: the Applications folder" : "Default: " + (prefs.installFolder as NSString).abbreviatingWithTildeInPath
    }

    private func option(_ title: String, _ detail: String, _ on: Bool, set: @escaping (Bool) -> Void) -> some View {
        VStack(spacing: 0) {
            SwitchRow(title: title, detail: detail, isOn: Binding(get: { on }, set: set)).accessibilityElement(children: .combine)
            SettingsDivider()
        }
    }

    private func heading(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
            Text(detail).font(.faint).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 8)
    }

    @ViewBuilder private func notesAndTags(_ app: SyncApp) -> some View {
        DrawerLabel("YOUR NOTES").padding(.top, 24).padding(.bottom, 8)
        SavedField(hint: "Why you track it, how you use it, who recommended it…", saved: app.note ?? "", tall: true) { text in change { LibraryEdits.setNote(app.key, text, in: &$0, now: $1) } }
        SavedField(hint: "Tags, separated by commas  (e.g. work, emulator, favorite)", saved: app.tags ?? "") { text in change { LibraryEdits.setTags(app.key, text, in: &$0, now: $1) } }.padding(.top, 8)
        if !app.tagList.isEmpty { ChipFlow { ForEach(app.tagList, id: \.self) { Pill(text: $0, kind: .accent) } }.padding(.top, 8) }
    }

    // MARK: the rest

    @ViewBuilder private func ending(_ app: SyncApp, _ facts: ReleaseFacts) -> some View {
        let busy = actions.isBusy(app), here = facts.isInstalled && install.canOpen(app)
        VStack(spacing: 8) {
            if facts.hasRelease && facts.installed != facts.latestTag { wide("Mark as installed (\(facts.latestTag))") { Task { await actions.markInstalled(app) } }.disabled(busy) }
            if !here && !app.trackSource { wide("Already on this Mac? Show where it is…") { Task { await actions.locate(app) } }.disabled(busy) }
            wide(facts.followText) { Task { await actions.toggleSource(app) } }.disabled(busy || actions.checking.contains(app.key))
            wide("Wrong project? Change repository…") { actions.changeRepository(app) }.disabled(busy)
            wide("Find a better match") { actions.findBetterMatch(app) }.disabled(busy)
            if here {
                wide("Show in Finder") { actions.showLocation(app) }
                wide("Move to another folder…") { Task { await actions.move(app) } }.disabled(busy)
            }
            if facts.isInstalled { wide("Uninstall from this Mac") { actions.askUninstall(app) }.disabled(busy) }
            wide(app.hidden ? "Unhide" : "Hide from library") { Task { await actions.toggleHidden(app) } }
            Button { actions.askRemove(app) } label: { Text(facts.isInstalled ? "Stop tracking (keeps it installed)" : "Stop tracking").frame(maxWidth: .infinity, alignment: .leading) }
                .buttonStyle(DangerButtonStyle(height: 38)).disabled(busy)
        }
        .padding(.top, 30)
    }

    private func wide(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading) }.buttonStyle(OutlineButtonStyle(height: 38))
    }

    private func row(_ name: String, _ value: String, last: Bool = false) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(name).font(.dim).foregroundStyle(Theme.dim)
                Spacer(minLength: 12)
                Text(value).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            }
            .padding(.vertical, 9)
            if !last { Divider().overlay(Theme.line.opacity(0.6)) }
        }
    }
}
