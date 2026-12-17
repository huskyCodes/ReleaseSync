import AppKit
import ReleaseSyncKit
import SwiftUI

/// Settings, Data: backups, safety copies, syncing with other devices, sharing a list, and housekeeping (in the Windows order).
struct DataSettings: View {
    @Environment(LanModel.self) private var lan

    var body: some View {
        BackupsCard()
        SafetyCopiesCard()
        DevicesCard()
        if lan.isAvailable { SettingsCard { FindDevicesSection() } }
        MaintenanceCard()
        AboutCard()
    }
}

// MARK: backups

private struct BackupsCard: View {
    @Environment(LibraryModel.self) private var model
    @Environment(ViewPrefs.self) private var prefs
    @Environment(Toasts.self) private var toasts
    @Environment(AddModel.self) private var add
    @Environment(UpdateScheduler.self) private var scheduler
    @State private var askRestore: (backup: LibraryBackup, fromWindows: Bool)?
    @State private var working = false

    var body: some View {
        @Bindable var prefs = prefs
        SettingsRows {
            SettingsHeading(title: "Scheduled backups to a folder you choose", text: "A copy of your library and settings kept somewhere other than this Mac (a NAS, an iCloud Drive or Dropbox folder, or an external drive), so a dead disk or a new Mac never costs you your setup. Your GitHub token and VirusTotal key are never included; they stay in your Keychain.")
            SettingRow(title: "Back up automatically", detail: "How often ReleaseSync saves a backup while it's running. If the location is offline, it tries again later.") {
                Picker("Back up automatically", selection: $prefs.backupEveryHours) { ForEach(ViewPrefs.backupIntervals, id: \.hours) { Text($0.name).tag($0.hours) } }.labelsHidden().frame(width: 160)
            }
            SettingsDivider()
            FolderRow(title: "Where to save backups", detail: "Pick any folder you can write to. ReleaseSync adds files named ReleaseSync-library-… and never touches anything else in it.", path: $prefs.backupFolder, defaultName: "No folder chosen")
            SettingsDivider()
            SettingRow(title: "How many to keep", detail: "Older backups beyond this are deleted automatically, so the folder doesn't grow forever.") {
                Picker("How many to keep", selection: $prefs.backupKeep) { ForEach(ViewPrefs.backupKeeps, id: \.count) { Text($0.name).tag($0.count) } }.labelsHidden().frame(width: 140)
            }
            SettingsDivider()
            SettingRow(title: "Back up now, or restore from a file", detail: "“Restore from a backup file…” brings back a backup made earlier, on this Mac, another Mac or a Windows PC. What you have now is saved first.") {
                HStack(spacing: 8) {
                    Button("Back up now") { Task { await backUp() } }.buttonStyle(PrimaryButtonStyle()).disabled(prefs.backupFolder.isEmpty || working)
                    Button("Restore from a backup file…") { chooseBackup() }.buttonStyle(SoftButtonStyle())
                }.fixedSize()
            }
            Text(Self.summary(prefs)).font(.dim).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true).padding(.bottom, 12)
            if let problem = scheduler.backupProblem { Text(problem).font(.dim).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true).padding(.bottom, 12) }
        }
        .confirmationDialog("Restore this backup?", isPresented: Binding(get: { askRestore != nil }, set: { if !$0 { askRestore = nil } }), titleVisibility: .visible) {
            Button("Restore", role: .destructive) {
                if let chosen = askRestore {
                    Task {
                        if let problem = await BackupService.restore(chosen.backup, to: model, prefs) { toasts.show(problem, .error) }
                        else { toasts.show("Your backup was restored. What you had is kept in Safety copies.", .success) }
                    }
                }
                askRestore = nil
            }
            Button("Cancel", role: .cancel) { askRestore = nil }
        } message: { Text(askRestore.map { Self.question($0.backup, fromWindows: $0.fromWindows) } ?? "") }
    }

    static func question(_ b: LibraryBackup, fromWindows: Bool) -> String {
        let n = b.library.apps.count, holds = "It holds \(n) app\(n == 1 ? "" : "s")" + (fromWindows ? " from ReleaseSync on Windows" : b.settings.isEmpty ? "" : " and your settings")
        return holds + ". Your library goes back to how it was in this file. Nothing is installed or removed, and what you have now is saved first, so you can undo this."
    }

    /// Where the scheduled backups stand, in a line or two.
    static func summary(_ prefs: ViewPrefs, now: Date = Date()) -> String {
        func when(_ d: Date) -> String { d.formatted(.dateTime.weekday().month().day().hour().minute()) }
        var lines: [String] = []
        if prefs.backupFolder.isEmpty { lines.append("Choose a folder to save backups into: a NAS, a cloud-synced folder like iCloud Drive, or an external drive.") }
        else if prefs.backupEveryHours == 0 { lines.append("Scheduled backups are off. You can still use “Back up now”.") }
        else if let last = prefs.lastBackup {
            let next = last.addingTimeInterval(Double(prefs.backupEveryHours) * 3600)
            lines.append("Next backup: \(next <= now ? "due now" : when(next)).")
        } else { lines.append("The first backup runs shortly.") }
        if let last = prefs.lastBackup { lines.append("Last successful backup: \(when(last)).") }
        return lines.joined(separator: "  ")
    }

    private func backUp() async {
        guard !model.isDemo else { return }
        working = true
        defer { working = false }
        if let problem = await scheduler.backUp() { toasts.show(problem, .error) } else { toasts.show("Backup saved", .success) }
    }

    private func chooseBackup() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json, .plainText, .zip]; panel.allowsMultipleSelection = false
        panel.message = "Choose a ReleaseSync backup"
        if !prefs.backupFolder.isEmpty { panel.directoryURL = URL(fileURLWithPath: prefs.backupFolder) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            switch await BackupService.read(url) {
            case .unreadable: toasts.show("That file isn't a backup ReleaseSync can read.", .error)
            case .backup(let backup, let fromWindows): askRestore = (backup, fromWindows)
            case .list(let text):           // an export or a list of links: its apps are added to what is here
                await add.importList(text, group: "", installAfter: false)
                toasts.show(add.importStatus, .info)
            }
        }
    }
}

// MARK: safety copies

private struct SafetyCopiesCard: View {
    @Environment(LibraryModel.self) private var model
    @Environment(ViewPrefs.self) private var prefs
    @Environment(Toasts.self) private var toasts
    @State private var copies: [LibraryStore.Copy] = []
    @State private var chosen: URL?
    @State private var askBack: LibraryStore.Copy?

    var body: some View {
        @Bindable var prefs = prefs
        SettingsRows {
            SettingsHeading(title: "Safety copies on this Mac", text: "ReleaseSync's own automatic undo. It quietly keeps recent copies of your library and settings next to it, so a damaged file or a bad import can be rolled back. Nothing to set up, and nothing leaves this Mac. For a copy kept somewhere else, use Scheduled backups above.")
            SwitchRow(title: "Keep automatic safety copies", detail: "Dated copies of your library, groups, notes, Try later list and settings (the last \(LibraryStore.copiesKept), at most one every 12 hours). If the library file is ever damaged, ReleaseSync repairs it from the newest good copy instead of starting empty.", isOn: $prefs.keepSafetyCopies)
            SettingsDivider()
            SettingRow(title: "Make a copy now", detail: "Handy right before a big import or clean-up.") {
                HStack(spacing: 8) {
                    Button("Copy now") { if let doc = model.doc, !model.isDemo { model.store.makeCopyNow(doc); refresh(); toasts.show("Copy saved", .success) } }.buttonStyle(SoftButtonStyle())
                    Button("Open folder") { Finder.open(copies.isEmpty ? model.store.folder : model.store.copiesFolder) }.buttonStyle(SoftButtonStyle())
                }.fixedSize()
            }
            SettingsDivider()
            SettingRow(title: "Go back to an earlier copy", detail: "Returns your library and settings to how they were at that time. What you have now is saved first, so you can undo this too.") {
                HStack(spacing: 8) {
                    Picker("Earlier copy", selection: $chosen) {
                        if copies.isEmpty { Text("No copies yet").tag(URL?.none) }
                        ForEach(copies) { Text($0.date.formatted(date: .abbreviated, time: .shortened)).tag(Optional($0.url)) }
                    }.labelsHidden().frame(width: 190)
                    Button("Restore…") { askBack = copies.first { $0.url == chosen } }.buttonStyle(DangerButtonStyle())
                }.fixedSize().disabled(copies.isEmpty)
            }
        }
        .onAppear(perform: refresh)
        .confirmationDialog("Go back to this copy?", isPresented: Binding(get: { askBack != nil }, set: { if !$0 { askBack = nil } }), titleVisibility: .visible) {
            Button("Go back", role: .destructive) {
                if let c = askBack {
                    Task {
                        guard let old = model.store.read(c) else { toasts.show("That copy can't be read, so nothing was changed.", .error); return }
                        if let problem = await BackupService.restore(old, to: model, prefs) { toasts.show(problem, .error) } else { toasts.show("Your library and settings were put back", .success) }
                        refresh()
                    }
                }
                askBack = nil
            }
            Button("Cancel", role: .cancel) { askBack = nil }
        } message: { Text("Your library and settings return to how they were at \(askBack?.date.formatted(date: .abbreviated, time: .shortened) ?? "that time"). What you have now is kept as a copy first.") }
    }

    private func refresh() {
        copies = model.store.copies()
        if !copies.contains(where: { $0.url == chosen }) { chosen = copies.first?.url }
    }
}

// MARK: your devices and sharing

private struct DevicesCard: View {
    @Environment(LibraryModel.self) private var model
    @Environment(ViewPrefs.self) private var prefs
    @Environment(Toasts.self) private var toasts
    @Environment(Navigator.self) private var nav
    @State private var name = ""
    @FocusState private var naming: Bool

    var body: some View {
        @Bindable var prefs = prefs
        SettingsRows {
            SettingsHeading(title: "Your devices and sharing", text: "These aren't backups. One keeps your devices in step; the other hands your list of apps to somebody else.")
            SettingRow(title: "Sync across your devices", detail: "Optional. Keeps your apps, groups, favorites, notes and Try later list the same on every device you set up. What's installed stays per device.") {
                Picker("Sync with", selection: Binding(get: { prefs.syncMode }, set: { prefs.syncMode = $0; Task { await model.sync() } })) {
                    Text("Off").tag(SyncConfig.Mode.off); Text("Private GitHub Gist").tag(SyncConfig.Mode.gist); Text("A shared folder").tag(SyncConfig.Mode.folder)
                }.labelsHidden().frame(width: 190)
            }
            if prefs.syncMode == .gist {
                Text("Your library is kept in a secret gist in your own GitHub account, using the token from the GitHub section (a classic token with the “gist” box ticked). Nothing goes to any other server. Add the same token on your other devices and they find it on their own.")
                    .font(.dim).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true).padding(.bottom, 8)
                SettingsDivider()
                SettingRow(title: "Gist", detail: "Created for you the first time you sync. You only need this if you want to point this Mac at a specific gist. If you deleted the gist, clear this and a new one is made.") {
                    TextField("Gist", text: $prefs.syncGistId, prompt: Text("Created on first sync")).labelsHidden().textFieldStyle(.roundedBorder).frame(width: 220)
                }
            }
            if prefs.syncMode == .folder {
                SettingsDivider()
                FolderRow(title: "Sync folder", detail: "Pick a folder that iCloud Drive, Dropbox or any sync app shares between your devices.", path: Binding(get: { prefs.syncFolderPath }, set: { prefs.syncFolderPath = $0; Task { await model.sync() } }), defaultName: "No folder chosen")
            }
            if prefs.syncMode != .off {
                SettingsDivider()
                SecretField(title: "Lock with a passphrase", target: SecretTarget.syncPassphrase, prompt: "Type your passphrase", saved: "A passphrase is set on this Mac.", empty: "No passphrase set.",
                            help: "Optional. Encrypts the synced library so nobody who can see the gist or folder can read it. Use the same passphrase on every device; if you forget it, a new sync file has to be started.",
                            check: { $0.count < 8 ? "Use at least 8 characters for the passphrase." : nil }, onChange: { _ in await model.sync() })
                    .padding(.vertical, 14)
                SettingsDivider()
                SettingRow(title: "This device's name", detail: "How this Mac appears in the list below.") {
                    TextField("This device's name", text: $name, prompt: Text(model.thisDevice.name)).labelsHidden().textFieldStyle(.roundedBorder).frame(width: 220)
                        .focused($naming).onSubmit(rename).onChange(of: naming) { _, on in if !on { rename() } }
                }
                SettingsDivider()
                SettingRow(title: "Sync now", detail: "It also syncs by itself a few seconds after you change something, and regularly looks for changes from your other devices.") {
                    HStack(spacing: 12) {
                        Button(model.isBusy ? "Syncing…" : "Sync now") { Task { await syncNow(model, toasts) } }.buttonStyle(SoftButtonStyle()).disabled(model.isBusy)
                    }
                }
                status
                devices.padding(.bottom, 14)
            }
            SettingsDivider()
            SettingRow(title: "Share or import a list of apps", detail: "Export just your list of apps (their links and groups) to give to someone, or import a list from a file or links. It leaves out your settings, notes and Try later list, so it's not a backup.") {
                Button("Import & Export") { nav.show(.importExport) }.buttonStyle(SoftButtonStyle()).fixedSize()
            }
        }
        .onAppear { name = prefs.deviceName }
    }

    private func rename() {
        let new = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard new != prefs.deviceName else { return }
        prefs.deviceName = new
        model.thisDevice.name = new.isEmpty ? (Host.current().localizedName ?? "This Mac") : new
        Task { await model.sync() }
    }

    @ViewBuilder private var status: some View {
        Group {
            switch model.syncState {
            case .idle: if let last = model.lastSynced { Text("Synced \(RelativeDateTimeFormatter.short.localizedString(for: last, relativeTo: Date()))").foregroundStyle(Theme.dim) }
            case .needsToken: Text("Add your GitHub token in the GitHub section first.").foregroundStyle(Theme.warn)
            case .needsPassphrase(let wrong): Text(wrong ? "That passphrase didn't open the synced library." : "The synced library is locked. Enter its passphrase.").foregroundStyle(Theme.warn)
            case .failed(let m), .keychainBlocked(let m): Text(m).foregroundStyle(Theme.danger)
            case .off, .syncing: EmptyView()
            }
        }
        .font(.dim).fixedSize(horizontal: false, vertical: true).padding(.bottom, 12)
    }

    @ViewBuilder private var devices: some View {
        if !model.devices.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(model.devices.enumerated()), id: \.element.id) { i, d in
                    let online = DeviceInventory.isOnline(d, peers: model.peers)
                    HStack(spacing: 14) {
                        Image(systemName: d.symbolName).font(.system(size: 17)).foregroundStyle(Theme.dim).frame(width: 28)
                        VStack(alignment: .leading, spacing: 1) {
                            Text((d.name.isEmpty ? "Unnamed device" : d.name) + (d.id == model.thisDevice.id ? " (this Mac)" : "")).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                            Text(d.appVersion.isEmpty ? d.platform : "\(d.platform)  ·  ReleaseSync \(d.appVersion)").font(.faint).foregroundStyle(Theme.faint)
                            if let summary = DeviceInventory.summary(of: model.peers[d.id]) { Text(summary).font(.faint).foregroundStyle(Theme.faint) }
                        }
                        Spacer()
                        HStack(spacing: 7) {
                            StatusLight(on: online)
                            Text(online ? "Online" : (d.id == model.thisDevice.id ? "This Mac" : "Seen \(d.lastSeen.friendlyAgo)")).font(.faint).foregroundStyle(online ? Theme.success : Theme.faint)
                        }
                    }
                    .padding(.vertical, 10)
                    if i < model.devices.count - 1 { SettingsDivider() }
                }
            }
            .padding(.horizontal, 14)
            .background(Theme.input, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        }
    }
}

// MARK: maintenance

private struct MaintenanceCard: View {
    @Environment(LibraryModel.self) private var model
    @Environment(ViewPrefs.self) private var prefs
    @Environment(Toasts.self) private var toasts
    @State private var askReset = false
    @State private var askUninstall = false

    var body: some View {
        SettingsRows {
            SettingRow(title: "Uninstall ReleaseSync", detail: "Moves ReleaseSync to the Trash. Apps you installed with it stay installed.") {
                Button("Uninstall…") { askUninstall = true }.buttonStyle(DangerButtonStyle()).fixedSize()
            }
            SettingsDivider()
            SettingRow(title: "Data folder", detail: "Where your library lives on this Mac.") {
                Button("Open folder") { Finder.open(model.store.folder) }.buttonStyle(SoftButtonStyle()).fixedSize()
            }
            SettingsDivider()
            SettingRow(title: "Clear update cache", detail: "The next check fetches everything about your apps' releases again, instead of only what changed.") {
                Button("Clear cache") { Task { await model.clearUpdateCache(); toasts.show("Cache cleared. The next check will fetch everything fresh.", .success) } }.buttonStyle(SoftButtonStyle()).fixedSize()
            }
            SettingsDivider()
            SettingRow(title: "Reset settings", detail: "Restore every preference to its default. Your library and token stay.") {
                Button("Reset settings") { askReset = true }.buttonStyle(DangerButtonStyle()).fixedSize()
            }
        }
        .confirmationDialog("Reset all settings?", isPresented: $askReset, titleVisibility: .visible) {
            Button("Reset settings", role: .destructive) {
                prefs.resetPreferences()
                Task { await LoginItem().set(false) }
                toasts.show("Settings reset to defaults", .success)
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Appearance, update and installation preferences return to their defaults, and ReleaseSync no longer opens at login. Your library, token and sync setup are kept.") }
        .alert("Uninstall ReleaseSync?", isPresented: $askUninstall) {
            Button("Move to Trash", role: .destructive) { uninstall(deleteData: false) }
            Button("Move to Trash and delete my data", role: .destructive) { uninstall(deleteData: true) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("ReleaseSync moves itself to the Trash and quits. Apps you installed with it stay installed. “Delete my data” also removes your library, settings and saved keys from this Mac (your synced copy, if any, stays online).") }
    }

    private func uninstall(deleteData: Bool) {
        Task { if let problem = await SelfUninstall.run(deleteData: deleteData) { toasts.show(problem, .error) } }
    }
}

enum Finder {
    /// Opens a folder, making it first if nothing has been saved there yet.
    static func open(_ folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }
}

/// Removes ReleaseSync from this Mac. The app and its files go to the Trash, so they can be put back; only the saved keys are deleted outright.
enum SelfUninstall {
    /// Quits when it worked; otherwise returns the problem. The app goes first: if that fails nothing else is touched.
    @MainActor static func run(deleteData: Bool) async -> String? {
        do { _ = try await NSWorkspace.shared.recycle([Bundle.main.bundleURL]) }
        catch { return "ReleaseSync couldn't be moved to the Trash: \(error.localizedDescription)" }
        await LoginItem().set(false)
        if deleteData {
            await Task.detached {
                let fm = FileManager.default
                for place in [FileManager.SearchPathDirectory.applicationSupportDirectory, .cachesDirectory] {
                    guard let folder = fm.urls(for: place, in: .userDomainMask).first?.appendingPathComponent("ReleaseSync", isDirectory: true), fm.fileExists(atPath: folder.path) else { continue }
                    try? fm.trashItem(at: folder, resultingItemURL: nil)
                }
                let keychain = KeychainSecretStore()
                for target in [SecretTarget.gitHubToken, SecretTarget.syncPassphrase, SecretTarget.virusTotalKey, EncryptedFileBlobStore.keyTarget] { try? keychain.delete(target) }
            }.value
            if let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
        }
        NSApp.terminate(nil)
        return nil
    }
}
