import AppKit
import ReleaseSyncKit
import SwiftUI

/// Settings, Data: syncing with other devices, backups, safety copies, sharing a list, and housekeeping.
struct DataSettings: View {
    var body: some View {
        SyncSettingsCard()
        BackupsCard()
        SafetyCopiesCard()
        MaintenanceCard()
        SettingsCard { FindDevicesSection() }
    }
}

// MARK: syncing

private struct SyncSettingsCard: View {
    @Environment(LibraryModel.self) private var model
    @Environment(ViewPrefs.self) private var prefs
    @Environment(Toasts.self) private var toasts
    @State private var name = ""

    var body: some View {
        @Bindable var prefs = prefs
        SettingsCard {
            Text("Sync across your devices").font(.h2).foregroundStyle(Theme.text)
            Text("Optional. ReleaseSync works fine on its own: your library lives on this Mac. Turn this on only if you also use ReleaseSync on another device and want your apps, groups, favorites, notes and Try later list kept the same on all of them. What's installed stays per device.")
                .font(.dim).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            SettingRow(title: "Sync with", detail: "A private GitHub Gist in your own account, or a folder that iCloud Drive, Dropbox or another sync app shares between your devices.") {
                Picker("", selection: Binding(get: { prefs.syncMode }, set: { prefs.syncMode = $0; Task { await model.sync() } })) {
                    Text("Off").tag(SyncConfig.Mode.off); Text("Private GitHub Gist").tag(SyncConfig.Mode.gist); Text("A shared folder").tag(SyncConfig.Mode.folder)
                }.labelsHidden().frame(width: 190)
            }
            if prefs.syncMode == .gist {
                Text("Your library is kept in a secret gist in your own GitHub account, using the token from the GitHub section (a classic token with the “gist” box ticked). Nothing goes to any other server. Add the same token on your other devices. The gist is created the first time you sync.")
                    .font(.faint).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
                SettingRow(title: "Gist id", detail: "Only needed to point this Mac at a particular gist. Leave empty to use (or create) the usual one.") {
                    TextField("", text: $prefs.syncGistId, prompt: Text("Automatic")).textFieldStyle(.roundedBorder).frame(width: 220)
                }
            }
            if prefs.syncMode == .folder {
                FolderRow(title: "Sync folder", detail: "A folder your sync app shares between your devices.", path: $prefs.syncFolderPath, defaultName: "Not chosen yet")
            }
            if prefs.syncMode != .off {
                SettingRow(title: "This device's name", detail: "How this Mac appears in the list of devices.") {
                    TextField("", text: $name, prompt: Text(DeviceIdentity.make().name)).textFieldStyle(.roundedBorder).frame(width: 220)
                        .onSubmit { prefs.deviceName = name; model.thisDevice.name = name.isEmpty ? DeviceIdentity.make().name : name }
                }
                SecretField(title: "Lock with a passphrase", target: SecretTarget.syncPassphrase, prompt: "Type your passphrase", saved: "A passphrase is saved in your Keychain.", empty: "No passphrase saved.",
                            help: "Optional. Locks the synced copy so nobody who can see the gist or folder can read it. Use the same passphrase on every device; if you forget it, a new sync file has to be started.", heading: false,
                            onChange: { await model.sync() })
                HStack(spacing: 12) {
                    Button { Task { await syncNow(model, toasts) } } label: { HStack(spacing: 8) { Image(systemName: "arrow.clockwise"); Text(model.isBusy ? "Syncing…" : "Sync now") } }
                        .buttonStyle(OutlineButtonStyle()).disabled(model.isBusy)
                    status
                }
                devices
            }
        }
        .onAppear { name = prefs.deviceName }
    }

    @ViewBuilder private var status: some View {
        switch model.syncState {
        case .idle: if let last = model.lastSynced { Text("Synced \(RelativeDateTimeFormatter.short.localizedString(for: last, relativeTo: Date()))").font(.faint).foregroundStyle(Theme.faint) }
        case .needsToken: Text("Add your GitHub token in the GitHub section first.").font(.faint).foregroundStyle(Theme.warn)
        case .needsPassphrase(let wrong): Text(wrong ? "That passphrase didn't open the synced library." : "The synced library is locked. Enter its passphrase.").font(.faint).foregroundStyle(Theme.warn)
        case .failed(let m), .keychainBlocked(let m): Text(m).font(.faint).foregroundStyle(Theme.danger)
        case .off, .syncing: EmptyView()
        }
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

// MARK: backups

private struct BackupsCard: View {
    @Environment(LibraryModel.self) private var model
    @Environment(ViewPrefs.self) private var prefs
    @Environment(Toasts.self) private var toasts
    @Environment(AddModel.self) private var add
    @State private var askRestore: SyncDoc?

    var body: some View {
        @Bindable var prefs = prefs
        SettingsCard {
            Text("Scheduled backups to a folder you choose").font(.h2).foregroundStyle(Theme.text)
            Text("A copy of your library kept somewhere other than this Mac: a NAS, an iCloud Drive or Dropbox folder, or an external drive, so a dead disk or a new Mac never costs you your setup. Your GitHub token and other keys are never included; they stay in your Keychain.")
                .font(.dim).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            FolderRow(title: "Where to save backups", detail: "Any folder you can write to. ReleaseSync adds files named ReleaseSync-library-… and never touches anything else in it.", path: $prefs.backupFolder, defaultName: "Not chosen yet")
            SettingsDivider()
            SettingRow(title: "Back up automatically", detail: "How often a backup is saved while ReleaseSync is open. If the folder is offline, it tries again later.") {
                Picker("", selection: $prefs.backupEveryDays) { Text("Off").tag(0); Text("Every day").tag(1); Text("Every week").tag(7) }.labelsHidden().frame(width: 130)
            }
            SettingsDivider()
            SettingRow(title: "How many to keep", detail: "Older backups beyond this are deleted automatically, so the folder doesn't grow forever.") {
                Picker("", selection: $prefs.backupKeep) { ForEach([3, 5, 10, 20, 50], id: \.self) { Text("\($0)").tag($0) } }.labelsHidden().frame(width: 80)
            }
            SettingsDivider()
            HStack(spacing: 10) {
                Button("Back up now") { backUp() }.buttonStyle(PrimaryButtonStyle(height: 34)).disabled(prefs.backupFolder.isEmpty)
                Button("Restore from a backup file…") { chooseBackup() }.buttonStyle(OutlineButtonStyle(height: 34))
                if let last = prefs.lastBackup { Text("Last backup \(RelativeDateTimeFormatter.short.localizedString(for: last, relativeTo: Date()))").font(.faint).foregroundStyle(Theme.faint) }
            }
        }
        .confirmationDialog("Restore this backup?", isPresented: Binding(get: { askRestore != nil }, set: { if !$0 { askRestore = nil } }), titleVisibility: .visible) {
            Button("Restore", role: .destructive) { if let doc = askRestore, let current = model.doc { model.store.makeCopyNow(current); model.replaceLibrary(with: doc); toasts.show("Your library was restored. The one you had is kept in Safety copies.", .success) }; askRestore = nil }
            Button("Cancel", role: .cancel) { askRestore = nil }
        } message: { Text("Your library goes back to how it was in this file. What you have now is saved first, so you can undo this.") }
    }

    private func backUp() {
        guard let doc = model.doc, !prefs.backupFolder.isEmpty else { return }
        do { try BackupService.write(doc, to: URL(fileURLWithPath: prefs.backupFolder, isDirectory: true), keep: prefs.backupKeep); prefs.lastBackup = Date(); toasts.show("Backup saved", .success) }
        catch { toasts.show("Couldn't save the backup: " + error.localizedDescription, .error) }
    }

    private func chooseBackup() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json, .plainText]; panel.allowsMultipleSelection = false
        if !prefs.backupFolder.isEmpty { panel.directoryURL = URL(fileURLWithPath: prefs.backupFolder) }
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url), data.count < 20_000_000, let text = String(data: data, encoding: .utf8) else { return }
        if let doc = BackupService.library(from: text) { askRestore = doc }
        else { Task { await add.importList(text, group: "", installAfter: false); toasts.show(add.importStatus, .info) } }
    }
}

// MARK: safety copies

private struct SafetyCopiesCard: View {
    @Environment(LibraryModel.self) private var model
    @Environment(Toasts.self) private var toasts
    @State private var copies: [LibraryStore.Copy] = []
    @State private var askBack: LibraryStore.Copy?

    var body: some View {
        SettingsCard {
            Text("Safety copies on this Mac").font(.h2).foregroundStyle(Theme.text)
            Text("ReleaseSync's own automatic undo. It quietly keeps recent copies of your library next to it (the last \(LibraryStore.copiesKept), at most one every 12 hours), so a damaged file or a bad import can be rolled back. Nothing to set up and nothing leaves this Mac; for a copy kept somewhere else, use the scheduled backups above.")
                .font(.dim).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Make a copy now") { if let doc = model.doc { model.store.makeCopyNow(doc); copies = model.store.copies(); toasts.show("Copy saved", .success) } }.buttonStyle(OutlineButtonStyle(height: 34))
                Button("Open the folder") { NSWorkspace.shared.open(model.store.copiesFolder.deletingLastPathComponent()) }.buttonStyle(OutlineButtonStyle(height: 34))
            }
            if !copies.isEmpty {
                SettingRow(title: "Go back to an earlier copy", detail: "Returns your library to how it was then. What you have now is saved first, so you can undo this too.") {
                    Menu("Choose…") { ForEach(copies) { c in Button(c.date.formatted(date: .abbreviated, time: .shortened)) { askBack = c } } }.menuStyle(.button).fixedSize()
                }
            }
        }
        .onAppear { copies = model.store.copies() }
        .confirmationDialog("Go back to this copy?", isPresented: Binding(get: { askBack != nil }, set: { if !$0 { askBack = nil } }), titleVisibility: .visible) {
            Button("Go back", role: .destructive) {
                if let c = askBack, let old = model.store.read(c), let current = model.doc { model.store.makeCopyNow(current); model.replaceLibrary(with: old); copies = model.store.copies(); toasts.show("Your library was put back", .success) }
                askBack = nil
            }
            Button("Cancel", role: .cancel) { askBack = nil }
        } message: { Text("Your library returns to how it was at \(askBack?.date.formatted(date: .abbreviated, time: .shortened) ?? "that time"). What you have now is kept as a copy first.") }
    }
}

// MARK: maintenance

private struct MaintenanceCard: View {
    @Environment(LibraryModel.self) private var model
    @Environment(ViewPrefs.self) private var prefs
    @Environment(Toasts.self) private var toasts
    @Environment(Navigator.self) private var nav
    @State private var askReset = false
    @State private var askUninstall = false
    @State private var alsoData = false

    var body: some View {
        SettingsCard {
            Text("Your list of apps, and housekeeping").font(.h2).foregroundStyle(Theme.text)
            SettingRow(title: "Share or import a list of apps", detail: "Export just your list of apps (their links and groups) to give to someone, or import a list from a file or links. It leaves out your notes and Try later list, so it's not a backup.") {
                Button("Import & Export") { nav.show(.importExport) }.buttonStyle(OutlineButtonStyle(height: 30))
            }
            SettingsDivider()
            SettingRow(title: "Data folder", detail: "Where your library lives on this Mac.") {
                Button("Open folder") { NSWorkspace.shared.open(model.store.folder) }.buttonStyle(OutlineButtonStyle(height: 30))
            }
            SettingsDivider()
            SettingRow(title: "Clear update cache", detail: "Forget what was saved about your apps' releases, so the next check fetches everything again.") {
                Button("Clear cache") { Task { await model.clearUpdateCache(); toasts.show("Cleared. The next check fetches everything again.", .success) } }.buttonStyle(OutlineButtonStyle(height: 30))
            }
            SettingsDivider()
            SettingRow(title: "Reset settings", detail: "Put every preference back to its default. Your library and token stay.") {
                Button("Reset settings") { askReset = true }.buttonStyle(OutlineButtonStyle(height: 30))
            }
            SettingsDivider()
            SettingRow(title: "Uninstall ReleaseSync", detail: "Moves ReleaseSync to the Trash. Apps you installed with it stay installed.") {
                Button("Uninstall…") { askUninstall = true }.buttonStyle(OutlineButtonStyle(height: 30))
            }
        }
        .confirmationDialog("Reset settings?", isPresented: $askReset, titleVisibility: .visible) {
            Button("Reset", role: .destructive) { prefs.resetPreferences(); toasts.show("Settings are back to their defaults", .success) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Your library, your token and your sync setup are not touched.") }
        .alert("Uninstall ReleaseSync?", isPresented: $askUninstall) {
            Button("Move to Trash", role: .destructive) { SelfUninstall.run(deleteData: false) }
            Button("Move to Trash and delete my data", role: .destructive) { SelfUninstall.run(deleteData: true) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("ReleaseSync moves itself to the Trash and quits. Apps you installed with it stay installed. “Delete my data” also removes your library, settings and saved keys from this Mac (your synced copy, if any, stays online).") }
    }
}

/// Removes ReleaseSync from this Mac. Everything goes to the Trash first, so it can be put back.
enum SelfUninstall {
    @MainActor static func run(deleteData: Bool) {
        let fm = FileManager.default
        if deleteData {
            var folders: [URL] = []
            if let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first { folders.append(support.appendingPathComponent("ReleaseSync", isDirectory: true)) }
            if let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first { folders.append(caches.appendingPathComponent("ReleaseSync", isDirectory: true)) }
            for f in folders where fm.fileExists(atPath: f.path) { try? fm.trashItem(at: f, resultingItemURL: nil) }
            let keychain = KeychainSecretStore()
            for target in [SecretTarget.gitHubToken, SecretTarget.syncPassphrase, SecretTarget.virusTotalKey, "ReleaseSync/CacheKey"] { try? keychain.delete(target) }
            if let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
        }
        NSWorkspace.shared.recycle([Bundle.main.bundleURL]) { _, _ in DispatchQueue.main.async { NSApp.terminate(nil) } }
    }
}
