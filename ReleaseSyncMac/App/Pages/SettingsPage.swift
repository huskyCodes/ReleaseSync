import AppKit
import ReleaseSyncKit
import ServiceManagement
import SwiftUI

/// Settings, in the same sections as the Windows app: General, GitHub, Updates, Installation, Security, Appearance and Data.
/// Secrets go to the Keychain and are never shown again. Everything here is saved as soon as it is changed.
struct SettingsPage: View {
    enum Section: String, CaseIterable, Identifiable {
        case general = "General", github = "GitHub", updates = "Updates", installation = "Installation", security = "Security", appearance = "Appearance", data = "Data"
        var id: String { rawValue }
    }

    @Environment(ViewPrefs.self) private var prefs
    @State private var section = Section.general

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: "Settings", subtitle: "Everything is saved as soon as you change it.").padding(.horizontal, Theme.pagePadding).padding(.top, 14)
            ChipStrip { ForEach(Section.allCases) { s in Chip(title: s.rawValue, selected: section == s) { section = s } } }
                .padding(.horizontal, Theme.pagePadding).padding(.vertical, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch section {
                    case .general: GeneralSettings()
                    case .github: GitHubSettings()
                    case .updates: UpdatesSettings()
                    case .installation: InstallationSettings()
                    case .security: SecuritySettings()
                    case .appearance: AppearanceSettings()
                    case .data: DataSettings()
                    }
                    AboutCard()
                }
                .frame(maxWidth: 820, alignment: .leading)
                .padding(.horizontal, Theme.pagePadding).padding(.bottom, 32)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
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

/// One setting: its name and a sentence about it on the left, the control on the right (the Windows `SettingRow`).
struct SettingRow<Control: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let control: () -> Control
    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                Text(detail).font(.faint).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            control()
        }
        .padding(.vertical, 8)
    }
}

struct SettingsDivider: View { var body: some View { Divider().overlay(Theme.line.opacity(0.6)) } }

struct SwitchRow: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool
    var body: some View { SettingRow(title: title, detail: detail) { Toggle("", isOn: $isOn).toggleStyle(.switch).labelsHidden() } }
}

/// A folder the person can choose, with a way back to the default.
struct FolderRow: View {
    let title: String
    let detail: String
    @Binding var path: String
    let defaultName: String
    var body: some View {
        SettingRow(title: title, detail: detail) {
            HStack(spacing: 8) {
                Text(path.isEmpty ? defaultName : (path as NSString).abbreviatingWithTildeInPath).font(.system(size: 12)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle).frame(maxWidth: 220, alignment: .trailing)
                Button("Choose…") { choose() }.buttonStyle(OutlineButtonStyle(height: 28))
                if !path.isEmpty { Button("Reset") { path = "" }.buttonStyle(OutlineButtonStyle(height: 28)) }
            }
        }
    }
    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true; panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { path = url.path }
    }
}

/// A secret kept in the Keychain. What is typed here is cleared as soon as it is saved, and a saved secret is never shown again.
struct SecretField: View {
    @Environment(LibraryModel.self) private var model
    let title: String, target: String, prompt: String, saved: String, empty: String, help: String
    var link: (title: String, url: URL)?
    var heading = true
    var buttonTitle = "Save"
    /// Called with the secret before it is kept; returning a problem stops it (the GitHub token is tried against GitHub first).
    var check: ((String) async -> String?)?
    var onChange: (() async -> Void)?
    @State private var text = ""
    @State private var isSaved = false
    @State private var problem: String?
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if heading { Text(title).font(.h2).foregroundStyle(Theme.text) } else { Text(title).font(.h3).foregroundStyle(Theme.text).padding(.top, 6) }
            Text(help).font(.dim).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                SecureField(title, text: $text, prompt: Text(prompt)).textFieldStyle(.plain).font(.system(size: 13)).labelsHidden()
                    .padding(.horizontal, 12).frame(height: 38)
                    .background(Theme.input, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
                    .onSubmit(save)
                Button(action: save) { HStack(spacing: 6) { if working { ProgressView().controlSize(.small) }; Text(buttonTitle) } }.buttonStyle(PrimaryButtonStyle(height: 38)).disabled(text.isEmpty || working)
            }
            HStack {
                Label(isSaved ? saved : empty, systemImage: isSaved ? "checkmark.circle.fill" : "circle.dashed")
                    .font(.system(size: 12.5)).foregroundStyle(isSaved ? Theme.success : Theme.faint)
                Spacer()
                if let link { Link(link.title, destination: link.url).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.accentText) }
                if isSaved { Button("Remove", role: .destructive, action: remove).buttonStyle(.plain).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.danger) }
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
                await onChange?()
            } catch { problem = "Couldn't save it. " + error.localizedDescription }
        }
    }

    private func remove() {
        Task {
            do {
                try await model.remove(target)
                isSaved = false; problem = nil
                await onChange?()
            } catch { problem = "Couldn't remove it. " + error.localizedDescription }
        }
    }
}

// MARK: General

private struct GeneralSettings: View {
    @Environment(ViewPrefs.self) private var prefs
    @Environment(Toasts.self) private var toasts
    @State private var atLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        @Bindable var prefs = prefs
        SettingsCard {
            SwitchRow(title: "Start at login", detail: "Open ReleaseSync in the background when you log in, so updates are always checked.",
                      isOn: Binding(get: { atLogin }, set: { on in
                          do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }; atLogin = SMAppService.mainApp.status == .enabled }
                          catch { atLogin = SMAppService.mainApp.status == .enabled; toasts.show("macOS wouldn't change that: " + error.localizedDescription, .warn) }
                      }))
            SettingsDivider()
            SwitchRow(title: "Show in the menu bar", detail: "Keep ReleaseSync's icon in the menu bar for quick access and to see how many updates are waiting.", isOn: $prefs.showMenuBar)
            SettingsDivider()
            SwitchRow(title: "Keep running when the window is closed", detail: "Closing the window keeps ReleaseSync running so scheduled checks continue. Quit it from the menu bar or with ⌘Q.", isOn: $prefs.keepRunning)
            SettingsDivider()
            SwitchRow(title: "Confirm before removing apps", detail: "Ask first when taking something out of your library or uninstalling it.", isOn: $prefs.confirmRemove)
        }
    }
}

// MARK: GitHub

/// Asks GitHub who a token belongs to (the token goes to api.github.com and nowhere else).
enum GitHubToken {
    static func verify(_ token: String) async -> (login: String?, problem: String?) {
        var r = URLRequest(url: URL(string: "https://api.github.com/user")!)
        r.timeoutInterval = 20
        r.setValue("Bearer \(token.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        r.setValue("ReleaseSync/1", forHTTPHeaderField: "User-Agent")
        guard let reply = try? await HTTP.live(r) else { return (nil, "Couldn't reach GitHub. Check your internet connection.") }
        switch reply.status {
        case 200:
            let login = (try? JSONSerialization.jsonObject(with: reply.body) as? [String: Any])?["login"] as? String
            return (login, nil)
        case 401: return (nil, "GitHub didn't accept that token. Check you copied all of it.")
        case 403: return (nil, "GitHub is limiting requests right now. Try again in a little while.")
        default: return (nil, "GitHub answered \(reply.status).")
        }
    }
}

private struct GitHubSettings: View {
    @Environment(LibraryModel.self) private var model
    @Environment(ViewPrefs.self) private var prefs
    @Environment(Toasts.self) private var toasts
    @State private var login: String?

    var body: some View {
        @Bindable var prefs = prefs
        SettingsCard {
            SecretField(title: "GitHub access token", target: SecretTarget.gitHubToken, prompt: "ghp_… or github_pat_…",
                        saved: login.map { "Saved. Signed in as @\($0)." } ?? "A token is saved in your Keychain.", empty: "No token saved yet.",
                        help: "Without a token GitHub allows about 60 requests per hour, enough for a handful of apps. A free personal access token raises that to 5,000 an hour, so you can track many more apps and check far more often. It stays in your Mac's Keychain and is sent only to GitHub. (To sync through a private Gist, tick the “gist” box when you make a classic token.)",
                        link: ("Create a token on GitHub", URL(string: "https://github.com/settings/tokens/new?scopes=gist&description=ReleaseSync")!),
                        buttonTitle: "Verify & save",
                        check: { token in
                            let r = await GitHubToken.verify(token)
                            if let problem = r.problem { return problem }
                            login = r.login
                            return nil
                        },
                        onChange: { await model.prepareClient(); await model.meter.update(from: model.sourceClient); await model.sync() })
        }
        SettingsCard {
            Text("Discover and your request allowance").font(.h2).foregroundStyle(Theme.text)
            Text("Browsing Discover reads live data from GitHub, which counts against the hourly allowance. A first visit to a category typically uses 100 to 250 requests; after that it is mostly remembered for hours or days. ReleaseSync also pauses its extras on its own when you are running low.")
                .font(.dim).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            SwitchRow(title: "Light mode", detail: "Loads only what you open: 15 projects per list instead of 36, and no background preparation of the other tabs. Uses a fraction of the requests (use Load more for extra). Switching tabs for the first time is slower.", isOn: Binding(get: { prefs.discoverLight }, set: { prefs.discoverLight = $0 }))
            SettingsDivider()
            SwitchRow(title: "Only show projects with Mac downloads", detail: "Checks each project once (about 1 request each, remembered for 3 days) and hides the ones with nothing to install on a Mac. Needs a token. Turn off to save requests.", isOn: Binding(get: { prefs.discoverMacOnly }, set: { prefs.discoverMacOnly = $0 }))
            SettingsDivider()
            SettingRow(title: "Show the explainer again", detail: "Brings back the short note about request use that appears the first time you open Discover.") {
                Button("Show it") { prefs.discoverIntroSeen = false; toasts.show("It will show the next time you open Discover", .info) }.buttonStyle(OutlineButtonStyle(height: 30))
            }
            let status = model.meter.status
            if status.limit > 0 && status.remaining >= 0 {
                Text("\(status.remaining.formatted()) of \(status.limit.formatted()) GitHub requests left this hour.").font(.faint).foregroundStyle(Theme.faint)
            }
        }
    }
}

// MARK: Updates

private struct UpdatesSettings: View {
    @Environment(ViewPrefs.self) private var prefs
    var body: some View {
        @Bindable var prefs = prefs
        SettingsCard {
            SettingRow(title: "Check for updates", detail: "How often ReleaseSync looks for new versions while it's open. Shorter intervals work best with a token. Checks that find nothing new cost nothing against GitHub's limit.") {
                Picker("", selection: $prefs.checkEveryHours) {
                    Text("Never").tag(0); Text("Every hour").tag(1); Text("Every 3 hours").tag(3); Text("Every 6 hours").tag(6); Text("Every 12 hours").tag(12); Text("Once a day").tag(24)
                }.labelsHidden().frame(width: 150)
            }
            SettingsDivider()
            SwitchRow(title: "Check when ReleaseSync opens", detail: "Run a check a moment after it starts.", isOn: $prefs.checkOnStart)
            SettingsDivider()
            SwitchRow(title: "Notify me about updates", detail: "Show a notification, once for each new version. macOS asks permission the first time.", isOn: $prefs.notifyOfUpdates)
            SettingsDivider()
            SwitchRow(title: "Install updates automatically", detail: "Download and install every update as soon as it's found. You can also turn this on for single apps, in their details.", isOn: $prefs.installUpdatesAutomatically)
            SettingsDivider()
            SwitchRow(title: "Include pre-releases for new apps", detail: "Track beta and nightly builds by default. You can change it for each app.", isOn: $prefs.defaultPrereleases)
            SettingsDivider()
            SettingRow(title: "Parallel checks", detail: "How many apps are checked at the same time.") {
                Picker("", selection: $prefs.parallelChecks) { ForEach([1, 2, 4, 6, 8], id: \.self) { Text("\($0)").tag($0) } }.labelsHidden().frame(width: 80)
            }
        }
    }
}

// MARK: Installation

private struct InstallationSettings: View {
    @Environment(ViewPrefs.self) private var prefs
    var body: some View {
        @Bindable var prefs = prefs
        SettingsCard {
            SwitchRow(title: "Install right after adding", detail: "When you add an app, download and install it straight away (you can untick this in the add window).", isOn: $prefs.installAfterAdding)
            SettingsDivider()
            SettingRow(title: "Preferred build", detail: "Which build to pick when a release offers several. Automatic matches your Mac (\(MacAssets.Arch.hardware == .arm64 ? "Apple silicon" : "Intel")).") {
                Picker("", selection: $prefs.preferredArch) { Text("Automatic").tag("auto"); Text("Apple silicon").tag("arm64"); Text("Intel").tag("x64") }.labelsHidden().frame(width: 150)
            }
            SettingsDivider()
            SettingRow(title: "Keep earlier versions", detail: "Before ReleaseSync replaces an app it keeps the version it replaces, so you can put it back. Older ones are deleted beyond this many.") {
                Picker("", selection: $prefs.backupsKept) { Text("Don't keep").tag(0); Text("1").tag(1); Text("2").tag(2); Text("3").tag(3); Text("5").tag(5) }.labelsHidden().frame(width: 130)
            }
            SettingsDivider()
            FolderRow(title: "Apps folder", detail: "Where new apps go. Updates always keep an app where it already is.", path: $prefs.installFolder, defaultName: "Applications")
            SettingsDivider()
            FolderRow(title: "Download folder", detail: "Files are downloaded here while they are used.", path: $prefs.downloadFolder, defaultName: "Cache folder")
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
        SettingsCard {
            Text("These checks run on every download, before it's installed. They lower the risk of installing something harmful, but no check can prove software is safe, so each one is a switch you control.")
                .font(.dim).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            SwitchRow(title: "Verify checksums and signatures", detail: "Compares each file with the checksum the project publishes, and checks the app's code signature with macOS. A wrong checksum or a broken signature always stops the install; apps that aren't signed or notarized ask you first. Cost: almost none.", isOn: $prefs.verifyDownloads)
            SettingsDivider()
            SwitchRow(title: "Look files up on VirusTotal", detail: "Shows how many of about 70 antivirus engines flag the file. A second opinion from many scanners. Needs a free VirusTotal key. It sends only the file's fingerprint (never the file) to VirusTotal, and a flag always asks you.", isOn: $prefs.useVirusTotal)
            SettingsDivider()
            SwitchRow(title: "Safety hints when adding", detail: "Shows plain-language context before you add something: how old the project is, how widely used, who publishes it. A young or small project isn't automatically unsafe.", isOn: $prefs.safetyHints)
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
        SettingsCard {
            SettingRow(title: "Theme", detail: "Follow your Mac, or always use light or dark.") {
                HStack(spacing: 8) { ForEach(ViewPrefs.Appearance.allCases, id: \.self) { a in Chip(title: a.rawValue, selected: prefs.appearance == a) { prefs.appearance = a } } }
            }
            SettingsDivider()
            SettingRow(title: "Library view", detail: "Cards show more detail; the list is denser.") {
                IconSwitch(options: [.init(value: ViewPrefs.Layout.grid, symbol: "square.grid.2x2", help: "Grid view"), .init(value: .list, symbol: "list.bullet", help: "List view")], selection: $prefs.viewMode)
            }
            SettingsDivider()
            SwitchRow(title: "Automatic groups", detail: "Sort apps into groups by type (Media, Developer tools…) for you. Turn off to use only your own groups.", isOn: $prefs.autoGroups)
            SettingsDivider()
            SwitchRow(title: "Group apps in the library", detail: "Organize the library into sections by group or type.", isOn: $prefs.groupItems)
            SettingsDivider()
            SwitchRow(title: "Reduce motion", detail: "Turn off sliding panels and fades.", isOn: $prefs.reduceMotion)
        }
    }
}

// MARK: About

private struct AboutCard: View {
    private static var version: String { (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "" }
    var body: some View {
        SettingsCard {
            HStack(spacing: 14) {
                BrandTile(size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text("ReleaseSync for Mac  \(Self.version)").font(.h2).foregroundStyle(Theme.text)
                    Text("Track, install and update apps straight from GitHub releases.").font(.dim).foregroundStyle(Theme.dim)
                }
            }
            Text("An independent project, not affiliated with or endorsed by GitHub, GitLab, Codeberg, VirusTotal or Apple. It never hosts or redistributes software; every download comes straight from the publisher. It collects nothing about you, has no accounts, and talks only to the sites your apps come from and to GitHub for your token.")
                .font(.faint).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
        }
    }
}
