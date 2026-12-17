import AppKit
import ReleaseSyncKit
import SwiftUI

/// Settings, in the same sections as the Windows app: General, GitHub, Updates, Installation, Security, Appearance and Data.
/// Secrets go to the Keychain and are never shown again. Everything here is saved as soon as it is changed.
struct SettingsPage: View {
    enum Section: String, CaseIterable, Identifiable {
        case general = "General", github = "GitHub", updates = "Updates", installation = "Installation", security = "Security", appearance = "Appearance", data = "Data"
        var id: String { rawValue }
    }

    @Environment(Navigator.self) private var nav

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: "Settings", subtitle: "Everything is saved automatically.").padding(.horizontal, Theme.pagePadding).padding(.top, 14)
            ChipFlow(spacing: 8) { ForEach(Section.allCases) { s in Chip(title: s.rawValue, selected: nav.settingsSection == s) { nav.settingsSection = s } } }
                .padding(.horizontal, Theme.pagePadding).padding(.top, 18).padding(.bottom, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch nav.settingsSection {
                    case .general: GeneralSettings()
                    case .github: GitHubSettings()
                    case .updates: UpdatesSettings()
                    case .installation: InstallationSettings()
                    case .security: SecuritySettings()
                    case .appearance: AppearanceSettings()
                    case .data: DataSettings()
                    }
                }
                .frame(maxWidth: 860, alignment: .leading)
                .padding(.horizontal, Theme.pagePadding).padding(.bottom, 40)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(nav.settingsSection)          // each section opens at its top
        }
    }
}

// MARK: building blocks

struct SettingsCard<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: EdgeInsets(top: 20, leading: 22, bottom: 20, trailing: 22))
    }
}

/// A card of settings under each other, with a line between them (the Windows `Section` style). Rows bring their own padding.
struct SettingsRows<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: EdgeInsets(top: 8, leading: 22, bottom: 8, trailing: 22))
    }
}

/// The heading and the few words at the top of a card of settings.
struct SettingsHeading: View {
    let title: String
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
            Text(text).font(.dim).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 14).padding(.bottom, 6)
    }
}

/// One setting: its name and a sentence about it on the left, the control on the right (the Windows `SettingRow`).
struct SettingRow<Control: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let control: () -> Control
    var body: some View {
        HStack(alignment: .center, spacing: 24) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text)
                Text(detail).font(.dim).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control().layoutPriority(1)
        }
        .padding(.vertical, Theme.look.compact ? 9 : 14)
        .accessibilityElement(children: .contain)
    }
}

struct SettingsDivider: View { var body: some View { Rectangle().fill(Theme.line).frame(height: 1) } }

struct SwitchRow: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool
    var body: some View { SettingRow(title: title, detail: detail) { Toggle(title, isOn: $isOn).toggleStyle(.switch).labelsHidden() } }
}

/// A line under a setting that needs the person to do something, with the button for it.
struct SettingsNote: View {
    let text: String
    let button: String
    let action: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn)
            Text(text).font(.dim).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            Button(button, action: action).buttonStyle(OutlineButtonStyle(height: 30)).fixedSize()
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Theme.warnSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.bottom, 14)
    }
}

/// A folder the person can choose, with a way back to the default and a look at it in Finder.
struct FolderRow: View {
    @Environment(Toasts.self) private var toasts
    let title: String
    let detail: String
    @Binding var path: String
    let defaultName: String
    /// Where the default is, when that is a folder worth opening.
    var defaultURL: URL?

    var body: some View {
        SettingRow(title: title, detail: detail) {
            HStack(spacing: 8) {
                Text(path.isEmpty ? defaultName : (path as NSString).abbreviatingWithTildeInPath).font(.system(size: 12.5)).foregroundStyle(path.isEmpty ? Theme.faint : Theme.text)
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: 170, alignment: .trailing).help(path)
                Button("Choose…") { choose() }.buttonStyle(OutlineButtonStyle(height: 30)).fixedSize()
                if !path.isEmpty { IconButton(symbol: "arrow.uturn.backward", help: defaultURL == nil && defaultName.hasPrefix("No") ? "Use no folder" : "Back to the default", size: 30) { path = "" } }
                if let url = path.isEmpty ? defaultURL : URL(fileURLWithPath: path, isDirectory: true) {
                    IconButton(symbol: "folder", help: "Open folder", size: 30) { if !NSWorkspace.shared.open(url) { toasts.show("That folder can't be opened right now.", .warn) } }
                }
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true; panel.allowsMultipleSelection = false
        panel.prompt = "Choose"; panel.message = title
        if !path.isEmpty { panel.directoryURL = URL(fileURLWithPath: path, isDirectory: true) }
        if panel.runModal() == .OK, let url = panel.url { path = url.path }
    }
}

/// A secret kept in the Keychain. What is typed here is cleared as soon as it is saved, and a saved secret is never shown again.
struct SecretField: View {
    @Environment(LibraryModel.self) private var model
    let title: String, target: String, prompt: String, saved: String, empty: String, help: String
    var link: (title: String, url: URL)?
    /// With a symbol the field starts with a big heading and this line under it; without one it is a smaller part of a card.
    var symbol: String?
    var subtitle = ""
    var buttonTitle = "Save"
    var removeTitle = "Remove"
    /// Called with the secret before it is kept; returning a problem stops it (the GitHub token is tried against GitHub first).
    var check: ((String) async -> String?)?
    /// Called after it was saved (true) or removed (false).
    var onChange: ((Bool) async -> Void)?
    @State private var text = ""
    @State private var isSaved = false
    @State private var problem: String?
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let symbol {
                HStack(spacing: 14) {
                    Image(systemName: symbol).font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.accentText).frame(width: 38, height: 38)
                        .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) { Text(title).font(.h2).foregroundStyle(Theme.text); Text(subtitle).font(.dim).foregroundStyle(Theme.dim) }
                }.padding(.bottom, 4)
            } else { Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text) }
            Text(help).font(.dim).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                SecureField(title, text: $text, prompt: Text(prompt).foregroundStyle(Theme.faint)).textFieldStyle(.plain).font(.system(size: 13)).labelsHidden()
                    .padding(.horizontal, 12).frame(height: 38)
                    .background(Theme.input, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
                    .onSubmit(save)
                Button(action: save) { HStack(spacing: 6) { if working { ProgressView().controlSize(.small) }; Text(buttonTitle) } }.buttonStyle(PrimaryButtonStyle(height: 38)).disabled(text.isEmpty || working)
            }
            HStack(spacing: 8) {
                if let link { Button(link.title) { NSWorkspace.shared.open(link.url) }.buttonStyle(SoftButtonStyle()).fixedSize() }
                if isSaved { Button(removeTitle, action: remove).buttonStyle(DangerButtonStyle()).fixedSize() }
                Label(isSaved ? saved : empty, systemImage: isSaved ? "checkmark.circle.fill" : "circle.dashed")
                    .font(.system(size: 12.5)).foregroundStyle(isSaved ? Theme.success : Theme.faint).padding(.leading, link != nil || isSaved ? 6 : 0)
            }
            if let problem { Text(problem).font(.system(size: 12.5)).foregroundStyle(Theme.danger).fixedSize(horizontal: false, vertical: true) }
        }
        .task { isSaved = await model.hasSecret(target) }
    }

    private func save() {
        guard !text.isEmpty, !working else { return }
        let value = text
        working = true
        Task {
            defer { working = false }
            if let check, let why = await check(value) { problem = why; return }
            text = ""
            do {
                try await model.save(value, as: target)
                problem = nil; isSaved = true
                await onChange?(true)
            } catch { problem = "Couldn't save it. " + error.localizedDescription }
        }
    }

    private func remove() {
        Task {
            do {
                try await model.remove(target)
                isSaved = false; problem = nil
                await onChange?(false)
            } catch { problem = "Couldn't remove it. " + error.localizedDescription }
        }
    }
}

// MARK: General

private struct GeneralSettings: View {
    @Environment(ViewPrefs.self) private var prefs
    @Environment(Toasts.self) private var toasts
    @State private var login = LoginItem()

    var body: some View {
        @Bindable var prefs = prefs
        SettingsRows {
            SwitchRow(title: "Start at login", detail: "Open ReleaseSync in the background when you log in, so updates are always checked.",
                      isOn: Binding(get: { login.state != .off }, set: { on in Task { await login.set(on); if let problem = login.problem { toasts.show(problem, .warn) } } }))
            if login.state == .needsApproval {
                SettingsNote(text: "macOS is waiting for your approval. Turn on ReleaseSync under Login Items in System Settings.", button: "Open System Settings") { LoginItem.openSystemSettings() }
            }
            SettingsDivider()
            SwitchRow(title: "Start in the background", detail: "When macOS opens ReleaseSync at login, keep its window out of the way. Opening it yourself always shows it.", isOn: $prefs.startInBackground)
            SettingsDivider()
            SwitchRow(title: "Show in the menu bar", detail: "Keep ReleaseSync in the menu bar for quick access and to see how many updates are waiting.", isOn: $prefs.showMenuBar)
            SettingsDivider()
            SwitchRow(title: "Keep running when the window is closed", detail: "Closing the window keeps ReleaseSync running so scheduled checks continue. Its Dock or menu bar icon brings the window back; ⌘Q quits.", isOn: $prefs.keepRunning)
            SettingsDivider()
            SettingRow(title: "Start page", detail: "The page ReleaseSync opens on.") {
                Picker("Start page", selection: $prefs.startPage) { ForEach(Page.primary) { Text($0.title).tag($0) } }.labelsHidden().frame(width: 160)
            }
            SettingsDivider()
            SwitchRow(title: "Confirm before removing apps", detail: "Ask first when taking something out of your library. Uninstalling an app always asks.", isOn: $prefs.confirmRemove)
        }
        .task { await login.refresh() }
        // the person may have changed it in System Settings meanwhile
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await login.refresh() } }
    }
}

// MARK: GitHub

/// Asks GitHub who a token belongs to (the token goes to api.github.com and nowhere else).
enum GitHubToken {
    static func verify(_ token: String) async -> (login: String?, rate: RateStatus?, problem: String?) {
        var r = URLRequest(url: URL(string: "https://api.github.com/user")!)
        r.timeoutInterval = 20
        r.setValue("Bearer \(token.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        r.setValue("ReleaseSync/1", forHTTPHeaderField: "User-Agent")
        guard let reply = try? await HTTP.live(r) else { return (nil, nil, "Couldn't reach GitHub. Check your internet connection.") }
        switch reply.status {
        case 200:
            let login = (try? JSONSerialization.jsonObject(with: reply.body) as? [String: Any])?["login"] as? String
            let h = reply.headers
            guard let limit = h["x-ratelimit-limit"].flatMap(Int.init), let left = h["x-ratelimit-remaining"].flatMap(Int.init) else { return (login, nil, nil) }
            return (login, RateStatus(limit: limit, remaining: left, reset: h["x-ratelimit-reset"].flatMap(Double.init).map(Date.init(timeIntervalSince1970:))), nil)
        case 401: return (nil, nil, "GitHub didn't accept that token. Check you copied all of it.")
        case 403: return (nil, nil, "GitHub is limiting requests right now. Try again in a little while.")
        default: return (nil, nil, "GitHub answered \(reply.status).")
        }
    }
}

private struct GitHubSettings: View {
    @Environment(LibraryModel.self) private var model
    @Environment(ViewPrefs.self) private var prefs
    @Environment(Toasts.self) private var toasts
    @Environment(ActivityLog.self) private var log
    @State private var hasToken = false

    var body: some View {
        @Bindable var prefs = prefs
        SettingsCard {
            SecretField(title: "GitHub access token", target: SecretTarget.gitHubToken, prompt: "ghp_… or github_pat_…", saved: "A token is saved in your Keychain.", empty: "No token saved. ReleaseSync works without one.",
                        help: "Without a token GitHub allows about 60 requests per hour, enough for a handful of apps. A free personal access token raises that to 5,000 per hour, so you can track many more apps and check far more often. It needs no special permissions for public repositories. Your token is kept in your Mac's Keychain, never in ReleaseSync's files, and it is only ever sent to api.github.com.",
                        link: ("Create a token on GitHub", URL(string: "https://github.com/settings/tokens")!),
                        symbol: "lock", subtitle: RateCard.text(model.meter.status, login: prefs.gitHubLogin, hasToken: hasToken || model.meter.status.limit > 60),
                        buttonTitle: "Verify & save", removeTitle: "Remove saved token",
                        check: { token in
                            let r = await GitHubToken.verify(token)
                            if let problem = r.problem { return problem }
                            if let rate = r.rate { model.meter.set(rate) }
                            prefs.gitHubLogin = r.login ?? ""
                            return nil
                        },
                        onChange: { saved in
                            hasToken = saved
                            if saved {
                                toasts.show(prefs.gitHubLogin.isEmpty ? "Token saved. Rate limit raised to 5,000/hour" : "Signed in as @\(prefs.gitHubLogin). Rate limit raised to 5,000/hour", .success)
                                log.add("GitHub token saved", .success)
                            } else {
                                prefs.gitHubLogin = ""; model.meter.set(RateStatus())
                                toasts.show("GitHub token removed", .info)
                            }
                            await model.sync()
                        })
        }
        .task { hasToken = await model.hasSecret(SecretTarget.gitHubToken) }
        SettingsRows {
            SettingsHeading(title: "Discover and your request allowance", text: "Browsing Discover reads live data from GitHub, which counts against the hourly allowance above. A first visit to a category typically uses 100 to 250 requests; after that it is mostly remembered for hours or days. ReleaseSync also pauses its extras on its own when you are running low.")
            SwitchRow(title: "Light mode", detail: "Loads only what you open: 15 projects per list instead of 36, and no background preparation of the other tabs. Good: uses a fraction of the requests (use Load more for extra). Cost: switching tabs for the first time takes a few seconds.", isOn: $prefs.discoverLight)
            SettingsDivider()
            SwitchRow(title: "Only show projects with Mac downloads", detail: "Checks each project once (about 1 request each, remembered for 3 days) and hides the ones with nothing to install on a Mac. Needs a token. Turn off to save requests.", isOn: $prefs.discoverMacOnly)
            SettingsDivider()
            SettingRow(title: "Show the explainer again", detail: "Brings back the short note about request use that appears the first time you open Discover.") {
                Button("Show it") { prefs.discoverIntroSeen = false; toasts.show("It will show the next time you open Discover", .info) }.buttonStyle(SoftButtonStyle())
            }
        }
    }
}

// MARK: Updates

private struct UpdatesSettings: View {
    @Environment(ViewPrefs.self) private var prefs
    @Environment(UpdateScheduler.self) private var scheduler
    @Environment(Notifier.self) private var notifier: Notifier?

    var body: some View {
        @Bindable var prefs = prefs
        SettingsRows {
            SettingRow(title: "Check for updates", detail: "How often ReleaseSync looks for new releases while it's running. Shorter intervals work best with a token.") {
                Picker("Check for updates", selection: $prefs.checkEveryMinutes) { ForEach(ViewPrefs.checkIntervals, id: \.minutes) { Text($0.name).tag($0.minutes) } }.labelsHidden().frame(width: 170)
            }
            SettingsDivider()
            SwitchRow(title: "Check when ReleaseSync starts", detail: "Run a check a moment after it opens.", isOn: $prefs.checkOnStart)
            SettingsDivider()
            SwitchRow(title: "Notify me about updates", detail: "Show a notification with an “Update all” button when new versions are found, once for each version.",
                      isOn: Binding(get: { prefs.notifyOfUpdates }, set: { on in prefs.notifyOfUpdates = on; if on { Task { await notifier?.ask() } } }))
            if prefs.notifyOfUpdates, notifier?.permission == .denied {
                SettingsNote(text: "Notifications from ReleaseSync are turned off in System Settings, so macOS won't show them.", button: "Open System Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                }
            }
            SettingsDivider()
            SwitchRow(title: "Install updates automatically", detail: "Download and install every update as soon as it's found. You can also enable this per app.", isOn: $prefs.installUpdatesAutomatically)
            SettingsDivider()
            SwitchRow(title: "Include pre-releases for new apps", detail: "Track beta and nightly builds by default. Changeable for each app.", isOn: $prefs.defaultPrereleases)
            SettingsDivider()
            SwitchRow(title: "Look for new versions of ReleaseSync", detail: "Shows a button in the sidebar when there is a newer ReleaseSync for the Mac. It opens the release page, where you can download it.",
                      isOn: Binding(get: { prefs.checkSelf }, set: { on in prefs.checkSelf = on; if on { Task { await scheduler.checkSelf() } } }))
            HStack(spacing: 10) {
                Button("Check now") { Task { await scheduler.selfUpdate.check(manual: true) } }.buttonStyle(SoftButtonStyle()).disabled(scheduler.selfUpdate.isChecking)
                if scheduler.selfUpdate.offer != nil { Button("Open the release page") { scheduler.selfUpdate.openPage() }.buttonStyle(PrimaryButtonStyle()) }
                Text(scheduler.selfUpdate.isChecking ? "Looking…" : scheduler.selfUpdate.status).font(.dim).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, 14)
            SettingsDivider()
            SettingRow(title: "Parallel checks", detail: "How many apps are checked at the same time.") {
                Picker("Parallel checks", selection: $prefs.parallelChecks) { ForEach([1, 2, 4, 6, 8], id: \.self) { Text("\($0)").tag($0) } }.labelsHidden().frame(width: 80)
            }
        }
        .task { await notifier?.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await notifier?.refresh() } }
    }
}

// MARK: Installation

private struct InstallationSettings: View {
    @Environment(ViewPrefs.self) private var prefs
    var body: some View {
        @Bindable var prefs = prefs
        SettingsRows {
            SwitchRow(title: "Install right after adding", detail: "When you add an app, download and install it immediately (you can untick this in the add window).", isOn: $prefs.installAfterAdding)
            SettingsDivider()
            SettingRow(title: "Preferred architecture", detail: "Which build to pick when a release offers several. Automatic matches your Mac (\(MacAssets.Arch.hardware == .arm64 ? "Apple silicon" : "Intel")).") {
                Picker("", selection: $prefs.preferredArch) { Text("Automatic").tag("auto"); Text("Apple silicon").tag("arm64"); Text("Intel").tag("x64") }.labelsHidden().frame(width: 150)
            }
            SettingsDivider()
            SettingRow(title: "Keep earlier versions", detail: "Before ReleaseSync replaces an app it keeps the version it replaces, so you can put it back. Older ones are deleted beyond this many.") {
                Picker("", selection: $prefs.backupsKept) { Text("Don't keep").tag(0); Text("1").tag(1); Text("2").tag(2); Text("3").tag(3); Text("5").tag(5) }.labelsHidden().frame(width: 130)
            }
            SettingsDivider()
            FolderRow(title: "Apps folder", detail: "Where new apps go. Updates always keep an app where it already is.", path: $prefs.installFolder, defaultName: "Applications", defaultURL: URL(fileURLWithPath: "/Applications", isDirectory: true))
            SettingsDivider()
            FolderRow(title: "Download folder", detail: "Disk images and zips are downloaded here before they are installed.", path: $prefs.downloadFolder, defaultName: "Cache folder")
            SettingsDivider()
            SwitchRow(title: "Keep downloaded files", detail: "Don't delete disk images and zips after installing.", isOn: $prefs.keepDownloads)
            SettingsDivider()
            SwitchRow(title: "Mark installed apps as downloaded", detail: "Like a browser download: macOS asks once before the first time you open an app. Turn off to skip that question (not recommended).", isOn: $prefs.markDownloaded)
        }
    }
}

// MARK: Security

private struct SecuritySettings: View {
    @Environment(ViewPrefs.self) private var prefs
    var body: some View {
        @Bindable var prefs = prefs
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "lock.shield").font(.system(size: 18, weight: .medium)).foregroundStyle(Theme.accentText).padding(.top, 1)
            Text("These checks run on every download, before it's installed. They lower the risk of installing something harmful, but no check can prove software is safe, so each one is a switch you control. Every row says what you gain and what it costs.")
                .font(.system(size: 13)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20).padding(.vertical, 16).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.accentSoftStrong, lineWidth: 1))
        SettingsRows {
            SwitchRow(title: "Verify checksums and signatures", detail: "Compares each file with the checksum the project publishes, and checks the app's code signature with macOS. Good: catches corrupted or tampered files, and apps that aren't signed or notarized ask you first. Cost: almost none.", isOn: $prefs.verifyDownloads)
            SettingsDivider()
            SwitchRow(title: "Check build provenance (GitHub)", detail: "For projects that publish it, confirms the file was built from the project's own source code. Good: spots files that didn't come from the real project. Cost: only a minority of projects publish this, so most downloads simply show nothing. That's normal, not a warning.", isOn: $prefs.checkProvenance)
            SettingsDivider()
            SwitchRow(title: "Look files up on VirusTotal", detail: "Shows how many of about 70 antivirus engines flag the file. Good: a second opinion from many scanners. Cost: needs a free VirusTotal key; it sends only the file's fingerprint (never the file) to a third party; free keys allow about 4 lookups a minute; brand-new releases are often unknown to it. Off by default.", isOn: $prefs.useVirusTotal)
            SettingsDivider()
            SwitchRow(title: "Safety hints when adding", detail: "Shows plain-language context: how old the project is, how widely used, who publishes it. Good: quick context before you add something unfamiliar. Cost: none, but a young or small project isn't automatically unsafe; they're hints, not verdicts.", isOn: $prefs.safetyHints)
        }
        if prefs.useVirusTotal {
            SettingsCard {
                SecretField(title: "VirusTotal key", target: SecretTarget.virusTotalKey, prompt: "Paste your API key", saved: "A VirusTotal key is saved in your Keychain.", empty: "No key saved yet.",
                            help: "Kept in your Mac's Keychain, never in ReleaseSync's files.", link: ("Get a free key", URL(string: "https://www.virustotal.com/gui/join-us")!))
            }
        }
    }
}

// MARK: Appearance

private struct AppearanceSettings: View {
    @Environment(ViewPrefs.self) private var prefs
    var body: some View {
        @Bindable var prefs = prefs
        SettingsRows {
            SettingRow(title: "Theme", detail: "Follow your Mac or pick a look.") {
                HStack(spacing: 8) { ForEach(ViewPrefs.Appearance.allCases, id: \.self) { a in Chip(title: a.rawValue, selected: prefs.appearance == a) { prefs.appearance = a } } }
            }
            SettingsDivider()
            SettingRow(title: "Accent color", detail: "Used for buttons, highlights and progress.") {
                HStack(spacing: 10) { ForEach(Array(zip(ViewPrefs.accents, Self.accentNames)), id: \.0) { hex, name in swatch(hex, name) } }
            }
            SettingsDivider()
            SettingRow(title: "Interface size", detail: "Scale the whole app up or down. ⌘ with plus, minus or 0 works anywhere.") {
                Picker("Interface size", selection: $prefs.interfaceScale) { ForEach(ViewPrefs.interfaceSizes, id: \.scale) { Text($0.name).tag($0.scale) } }.labelsHidden().frame(width: 100)
            }
            SettingsDivider()
            SettingRow(title: "Density", detail: "Compact fits roughly 50% more on screen: smaller icons, tighter spacing and narrower cards, so more columns fit in Library, Discover and Try later. Nothing is hidden. Comfortable gives everything room to breathe.") {
                HStack(spacing: 8) { ForEach(ViewPrefs.Density.allCases, id: \.self) { d in Chip(title: d.rawValue, selected: prefs.density == d) { prefs.density = d } } }.fixedSize()
            }
            SettingsDivider()
            SettingRow(title: "Library view", detail: "Cards show more detail; the list is denser.") {
                IconSwitch(options: [.init(value: ViewPrefs.Layout.grid, symbol: "square.grid.2x2", help: "Grid view"), .init(value: .list, symbol: "list.bullet", help: "List view")], selection: $prefs.viewMode)
            }
            SettingsDivider()
            SwitchRow(title: "Automatic groups", detail: "Sort apps into groups by type (Media, Developer Tools…) for you. Turn off to use only your own groups: the automatic ones disappear, and come back when you turn it on again.", isOn: $prefs.autoGroups)
            SettingsDivider()
            SwitchRow(title: "Group apps in the library", detail: "Organize the library into sections by group or type.", isOn: $prefs.groupItems)
            SettingsDivider()
            SwitchRow(title: "Reduce motion", detail: "Turn off sliding panels and fades. They are also off when your Mac is set to reduce motion.", isOn: $prefs.reduceMotion)
        }
    }

    private static let accentNames = ["Blue", "Violet", "Pink", "Red", "Orange", "Green", "Cyan", "Grey"]

    private func swatch(_ hex: String, _ name: String) -> some View {
        Button { prefs.accentHex = hex } label: {
            Circle().fill(Color(hex: Color.rgb(hex) ?? 0)).frame(width: 24, height: 24)
                .overlay { if prefs.accentHex == hex { Circle().strokeBorder(Theme.text, lineWidth: 2).padding(-4) } }
                .contentShape(Circle())
        }
        .buttonStyle(.plain).help(name).accessibilityLabel(name).accessibilityAddTraits(prefs.accentHex == hex ? .isSelected : [])
    }
}

// MARK: About

struct AboutCard: View {
    var body: some View {
        SettingsCard {
            HStack(spacing: 14) {
                BrandTile(size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text("ReleaseSync \(SelfUpdate.appVersion)").font(.h2).foregroundStyle(Theme.text)
                    Text("Track, install and update apps straight from GitHub releases.").font(.dim).foregroundStyle(Theme.dim)
                }
            }
            Text(About.line + " It never hosts or redistributes software; every download comes straight from the publisher.")
                .font(.faint).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
        }
    }
}
