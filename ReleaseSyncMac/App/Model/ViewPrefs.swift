import Foundation
import Observation
import ReleaseSyncKit

/// How the person likes the pages laid out: grid or list, sorting, grouping, light or dark. These are ordinary preferences, kept in the
/// app's preferences. (Secrets are never kept here: they live in the Keychain.) The names and defaults follow the Windows app's settings.
@MainActor
@Observable
final class ViewPrefs {
    enum Layout: String { case grid = "Grid", list = "List" }
    enum Appearance: String, CaseIterable { case system = "System", dark = "Dark", light = "Light" }

    enum Density: String, CaseIterable { case comfortable = "Comfortable", compact = "Compact" }

    /// The choices offered in Settings (the same ones as on Windows).
    static let accents = ["#6C8CFF", "#8B5CF6", "#EC6BA8", "#F2685B", "#F59E42", "#3DC48C", "#22B8CF", "#94A3B8"]
    static let interfaceSizes: [(name: String, scale: Double)] = [("80%", 0.8), ("90%", 0.9), ("100%", 1), ("110%", 1.1), ("125%", 1.25), ("150%", 1.5)]
    static let checkIntervals: [(name: String, minutes: Int)] = [("Every 15 minutes", 15), ("Every 30 minutes", 30), ("Every hour", 60), ("Every 3 hours", 180), ("Every 6 hours", 360), ("Every 12 hours", 720), ("Daily", 1440), ("Manually only", 0)]
    static let backupIntervals: [(name: String, hours: Int)] = [("Off", 0), ("Every 6 hours", 6), ("Every 12 hours", 12), ("Daily", 24), ("Every 3 days", 72), ("Weekly", 168), ("Every 2 weeks", 336), ("Monthly", 720)]
    static let backupKeeps: [(name: String, count: Int)] = [("Newest 5", 5), ("Newest 10", 10), ("Newest 30", 30), ("Newest 100", 100), ("Keep all", 0)]

    static let librarySorts = ["Name", "Recently updated", "Recently added", "Status"]
    static let trySorts: [(name: String, key: String)] = [("Recently saved", "recent"), ("Oldest first", "oldest"), ("Name A–Z", "name"), ("Most stars", "stars"), ("Type", "type")]

    let defaults: UserDefaults
    @ObservationIgnored private var loading = true

    var viewMode = Layout.grid { didSet { save("ViewMode", viewMode.rawValue) } }
    var sort = "Name" { didSet { save("SortMode", sort) } }
    var groupItems = true { didSet { save("GroupItems", groupItems) } }
    var autoGroups = true { didSet { save("AutoGroups", autoGroups) } }
    /// The library's sections that are folded, by name.
    var foldedSections = Set<String>() { didSet { save("FoldedSections", foldedSections.sorted()) } }
    var tryViewMode = Layout.grid { didSet { save("TryViewMode", tryViewMode.rawValue) } }
    var trySort = "recent" { didSet { save("TrySort", trySort) } }
    var tryGroup = true { didSet { save("TryGroup", tryGroup) } }
    var appearance = Appearance.system { didSet { save("Theme", appearance.rawValue) } }

    var discoverMode = DiscoverMode.trending { didSet { save("DiscoverMode", discoverMode.rawValue) } }
    var discoverCategory = "all" { didSet { save("DiscoverCategory", discoverCategory) } }
    /// Compare rankings with last week's instead of yesterday's.
    var discoverCompareWeek = false { didSet { save("DiscoverCompareWeek", discoverCompareWeek) } }
    /// Hide projects with nothing for the Mac (each one checked once, about one request).
    var discoverMacOnly = true { didSet { save("DiscoverMacOnly", discoverMacOnly) } }
    /// Light mode asks GitHub for about a third as much.
    var discoverLight = false { didSet { save("DiscoverLight", discoverLight) } }
    /// Sync with other devices (a private Gist or a shared folder). Off until the person turns it on; the library works fully without it.
    var syncMode = SyncConfig.Mode.off { didSet { save("SyncMode", syncMode.rawValue) } }
    var syncFolderPath = "" { didSet { save("SyncFolder", syncFolderPath) } }
    var syncGistId = "" { didSet { save("SyncGistId", syncGistId) } }
    /// How this Mac is named in the list of devices.
    var deviceName = "" { didSet { save("DeviceName", deviceName) } }
    /// The GitHub name the saved token belongs to, shown in the sidebar (it is not a secret).
    var gitHubLogin = "" { didSet { save("GitHubLogin", gitHubLogin) } }
    /// How often to look for new versions while the app is running; 0 is only when asked.
    var checkEveryMinutes = 360 { didSet { save("CheckEveryMinutes", checkEveryMinutes) } }
    /// Tell the person once about each new version.
    var notifyOfUpdates = true { didSet { save("NotifyOfUpdates", notifyOfUpdates) } }
    var discoverIntroSeen = false { didSet { save("DiscoverIntroSeen", discoverIntroSeen) } }
    /// Whose stars the Your stars tab shows.
    var starsUser = "" { didSet { save("StarsUser", starsUser) } }

    // Scan
    /// Folders to look for apps in, besides the usual ones.
    var scanFolders: [String] = [] { didSet { save("ScanFolders", scanFolders) } }
    /// Leave App Store apps and those of big companies out of the list of other apps.
    var scanHideUnlikely = true { didSet { save("ScanHideUnlikely", scanHideUnlikely) } }
    /// Which project an app comes from, as the person confirmed it: the app's identifier to "github owner/repo".
    var scanLinks: [String: String] = [:] { didSet { save("ScanLinks", scanLinks) } }
    /// Projects (their library keys) the person said an app does not come from.
    var scanDismissed: [String: [String]] = [:] { didSet { save("ScanDismissed", scanDismissed) } }

    // General
    /// Show ReleaseSync's icon in the menu bar, with the number of updates waiting.
    var showMenuBar = true { didSet { save("ShowMenuBar", showMenuBar) } }
    /// Closing the window keeps ReleaseSync running (in the menu bar) so scheduled checks go on.
    var keepRunning = true { didSet { save("KeepRunning", keepRunning) } }
    /// When macOS opens ReleaseSync at login, don't show the window.
    var startInBackground = true { didSet { save("StartInBackground", startInBackground) } }
    /// The page ReleaseSync opens on.
    var startPage = Page.library { didSet { save("StartPage", startPage.rawValue) } }
    var confirmRemove = true { didSet { save("ConfirmRemove", confirmRemove) } }

    // Updates
    var checkOnStart = true { didSet { save("CheckOnStart", checkOnStart) } }
    /// Install every update as soon as it is found (each app can also be set on its own).
    var installUpdatesAutomatically = false { didSet { save("InstallUpdatesAutomatically", installUpdatesAutomatically) } }
    var defaultPrereleases = false { didSet { save("DefaultPrereleases", defaultPrereleases) } }
    /// Look for new versions of ReleaseSync itself.
    var checkSelf = true { didSet { save("CheckSelf", checkSelf) } }
    var parallelChecks = 4 { didSet { save("ParallelChecks", parallelChecks) } }

    // Installation
    var installAfterAdding = true { didSet { save("InstallAfterAdding", installAfterAdding) } }
    /// "auto" matches this Mac; "arm64" or "x64" asks for that build.
    var preferredArch = "auto" { didSet { save("PreferredArch", preferredArch); MacAssets.Arch.override = Self.arch(preferredArch) } }
    /// How many earlier versions of an app are kept when it is replaced (0: none).
    var backupsKept = 2 { didSet { save("BackupsKept", backupsKept) } }
    /// Where new apps go; empty means /Applications.
    var installFolder = "" { didSet { save("InstallFolder", installFolder) } }
    /// Where downloads are kept while they are used; empty means the cache folder.
    var downloadFolder = "" { didSet { save("DownloadFolder", downloadFolder) } }
    var keepDownloads = false { didSet { save("KeepDownloads", keepDownloads) } }
    /// Mark installed apps as downloaded from the internet, so macOS asks once before the first launch (like a browser download).
    var markDownloaded = true { didSet { save("MarkDownloaded", markDownloaded) } }

    // Security
    var verifyDownloads = true { didSet { save("VerifyDownloads", verifyDownloads) } }
    /// Ask GitHub whether it has a record of where a download was built.
    var checkProvenance = true { didSet { save("CheckProvenance", checkProvenance) } }
    var useVirusTotal = false { didSet { save("UseVirusTotal", useVirusTotal) } }
    var safetyHints = true { didSet { save("SafetyHints", safetyHints) } }

    // Appearance
    var accentHex = ViewPrefs.accents[0] { didSet { save("AccentHex", accentHex); Theme.look.setAccent(accentHex) } }
    var density = Density.comfortable { didSet { save("Density", density.rawValue); Theme.look.compact = density == .compact } }
    /// How big the whole window is drawn (1 is normal).
    var interfaceScale = 1.0 { didSet { save("InterfaceScale", interfaceScale) } }
    var reduceMotion = false { didSet { save("ReduceMotion", reduceMotion); Theme.look.reduceMotion = reduceMotion } }
    /// The sidebar shows icons only.
    var sidebarCollapsed = false { didSet { save("SidebarCollapsed", sidebarCollapsed) } }

    // Backups
    var backupFolder = "" { didSet { save("BackupFolder", backupFolder) } }
    /// 0 is off; otherwise a backup this often while ReleaseSync is running.
    var backupEveryHours = 0 { didSet { save("BackupEveryHours", backupEveryHours) } }
    /// How many backups stay in the folder; 0 keeps them all.
    var backupKeep = 10 { didSet { save("BackupKeep", backupKeep) } }
    /// Keep dated copies of the library beside it on this Mac.
    var keepSafetyCopies = true { didSet { save("KeepSafetyCopies", keepSafetyCopies) } }
    var lastBackup: Date? { didSet { save("LastBackup", lastBackup?.timeIntervalSince1970 ?? 0) } }

    /// What the installer needs from the settings (the VirusTotal key is added separately: it comes from the Keychain).
    func installerSettings() -> InstallerSettings {
        InstallerSettings(applicationsFolder: installFolder.isEmpty ? nil : URL(fileURLWithPath: installFolder, isDirectory: true),
                          downloadsFolder: downloadFolder.isEmpty ? nil : URL(fileURLWithPath: downloadFolder, isDirectory: true),
                          keepDownloads: keepDownloads, markDownloaded: markDownloaded, backupsKept: backupsKept, verify: verifyDownloads, virusTotalKey: nil, checkProvenance: checkProvenance)
    }

    static func arch(_ name: String) -> MacAssets.Arch? { name == "arm64" ? .arm64 : (name == "x64" ? .x64 : nil) }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        viewMode = Layout(rawValue: defaults.string(forKey: "ViewMode") ?? "") ?? .grid
        sort = defaults.string(forKey: "SortMode").flatMap { Self.librarySorts.contains($0) ? $0 : nil } ?? "Name"
        groupItems = defaults.object(forKey: "GroupItems") as? Bool ?? true
        autoGroups = defaults.object(forKey: "AutoGroups") as? Bool ?? true
        foldedSections = Set(defaults.stringArray(forKey: "FoldedSections") ?? [])
        tryViewMode = Layout(rawValue: defaults.string(forKey: "TryViewMode") ?? "") ?? .grid
        trySort = defaults.string(forKey: "TrySort").flatMap { s in Self.trySorts.contains { $0.key == s } ? s : nil } ?? "recent"
        tryGroup = defaults.object(forKey: "TryGroup") as? Bool ?? true
        appearance = Appearance(rawValue: defaults.string(forKey: "Theme") ?? "") ?? .system
        discoverMode = DiscoverMode(rawValue: defaults.string(forKey: "DiscoverMode") ?? "") ?? .trending
        discoverCategory = defaults.string(forKey: "DiscoverCategory").flatMap { k in DiscoverCatalog.categories.contains { $0.key == k } ? k : nil } ?? "all"
        discoverCompareWeek = defaults.object(forKey: "DiscoverCompareWeek") as? Bool ?? false
        discoverMacOnly = defaults.object(forKey: "DiscoverMacOnly") as? Bool ?? true
        discoverLight = defaults.object(forKey: "DiscoverLight") as? Bool ?? false
        discoverIntroSeen = defaults.object(forKey: "DiscoverIntroSeen") as? Bool ?? false
        starsUser = defaults.string(forKey: "StarsUser") ?? ""
        // (the first Mac versions kept hours, and days for backups)
        let minutes = defaults.object(forKey: "CheckEveryMinutes") as? Int ?? (defaults.object(forKey: "CheckEveryHours") as? Int).map { $0 * 60 } ?? 360
        checkEveryMinutes = Self.checkIntervals.contains { $0.minutes == minutes } ? minutes : 360
        notifyOfUpdates = defaults.object(forKey: "NotifyOfUpdates") as? Bool ?? true
        syncMode = SyncConfig.Mode(rawValue: defaults.string(forKey: "SyncMode") ?? "") ?? .off
        syncFolderPath = defaults.string(forKey: "SyncFolder") ?? ""
        syncGistId = defaults.string(forKey: "SyncGistId") ?? ""
        deviceName = defaults.string(forKey: "DeviceName") ?? ""
        gitHubLogin = defaults.string(forKey: "GitHubLogin") ?? ""
        func flag(_ k: String, _ d: Bool) -> Bool { defaults.object(forKey: k) as? Bool ?? d }
        func number(_ k: String, _ d: Int, _ range: ClosedRange<Int>) -> Int { let v = defaults.object(forKey: k) as? Int ?? d; return range.contains(v) ? v : d }
        showMenuBar = flag("ShowMenuBar", true); keepRunning = flag("KeepRunning", true); confirmRemove = flag("ConfirmRemove", true)
        checkOnStart = flag("CheckOnStart", true); installUpdatesAutomatically = flag("InstallUpdatesAutomatically", false); defaultPrereleases = flag("DefaultPrereleases", false)
        parallelChecks = number("ParallelChecks", 4, 1...8)
        installAfterAdding = flag("InstallAfterAdding", true)
        preferredArch = ["auto", "arm64", "x64"].contains(defaults.string(forKey: "PreferredArch") ?? "") ? defaults.string(forKey: "PreferredArch")! : "auto"
        backupsKept = number("BackupsKept", 2, 0...5)
        installFolder = defaults.string(forKey: "InstallFolder") ?? ""; downloadFolder = defaults.string(forKey: "DownloadFolder") ?? ""
        keepDownloads = flag("KeepDownloads", false); markDownloaded = flag("MarkDownloaded", true)
        verifyDownloads = flag("VerifyDownloads", true); checkProvenance = flag("CheckProvenance", true); useVirusTotal = flag("UseVirusTotal", false); safetyHints = flag("SafetyHints", true)
        startInBackground = flag("StartInBackground", true); checkSelf = flag("CheckSelf", true); keepSafetyCopies = flag("KeepSafetyCopies", true); sidebarCollapsed = flag("SidebarCollapsed", false)
        startPage = Page(rawValue: defaults.string(forKey: "StartPage") ?? "") ?? .library
        reduceMotion = flag("ReduceMotion", false)
        accentHex = defaults.string(forKey: "AccentHex").flatMap { Self.accents.contains($0) ? $0 : nil } ?? Self.accents[0]
        density = Density(rawValue: defaults.string(forKey: "Density") ?? "") ?? .comfortable
        interfaceScale = (defaults.object(forKey: "InterfaceScale") as? Double).flatMap { v in Self.interfaceSizes.contains { $0.scale == v } ? v : nil } ?? 1
        backupFolder = defaults.string(forKey: "BackupFolder") ?? ""
        let hours = defaults.object(forKey: "BackupEveryHours") as? Int ?? (defaults.object(forKey: "BackupEveryDays") as? Int).map { $0 * 24 } ?? 0
        backupEveryHours = Self.backupIntervals.contains { $0.hours == hours } ? hours : 0
        backupKeep = number("BackupKeep", 10, 0...100)
        if !Self.backupKeeps.contains(where: { $0.count == backupKeep }) { backupKeep = 10 }
        lastBackup = (defaults.object(forKey: "LastBackup") as? Double).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
        scanFolders = defaults.stringArray(forKey: "ScanFolders") ?? []; scanHideUnlikely = flag("ScanHideUnlikely", true)
        scanLinks = defaults.dictionary(forKey: "ScanLinks") as? [String: String] ?? [:]; scanDismissed = defaults.dictionary(forKey: "ScanDismissed") as? [String: [String]] ?? [:]
        MacAssets.Arch.override = Self.arch(preferredArch)
        Theme.look.setAccent(accentHex); Theme.look.compact = density == .compact; Theme.look.reduceMotion = reduceMotion
        loading = false
    }

    /// One step bigger or smaller (⌘+ and ⌘-), as far as the choices go.
    func stepInterfaceSize(_ direction: Int) {
        let i = Self.interfaceSizes.firstIndex { $0.scale == interfaceScale } ?? 2
        interfaceScale = Self.interfaceSizes[min(max(i + direction, 0), Self.interfaceSizes.count - 1)].scale
    }

    var syncConfig: SyncConfig {
        SyncConfig(mode: syncMode, folder: syncFolderPath.isEmpty ? nil : URL(fileURLWithPath: syncFolderPath, isDirectory: true), gistId: syncGistId.trimmingCharacters(in: .whitespaces).isEmpty ? nil : syncGistId)
    }

    /// Puts every preference back to how a new install has it. (The library, the token and the sync setup are not touched.)
    func resetPreferences() {
        let keep = ["SyncMode", "SyncFolder", "SyncGistId", "DeviceName", "DeviceId", "BackupFolder", "LanPairs", "FindMyDevices", "UpdatesTold", "GitHubLogin", "SelfUpdateTold", "LastCheck", "LastBackup", "ScanLinks", "ScanDismissed"]
        for key in defaults.dictionaryRepresentation().keys where !keep.contains(key) && !key.hasPrefix("Apple") && !key.hasPrefix("NS") { defaults.removeObject(forKey: key) }
        adopt(ViewPrefs(defaults: defaults))
    }

    /// The preferences that go into backups and safety copies. Left out: what belongs to this one Mac (its name, its devices, what it was told), the sync
    /// setup, and the security checks, so that a file can never turn those off.
    nonisolated static let backedUp = ["ViewMode", "SortMode", "GroupItems", "AutoGroups", "FoldedSections", "TryViewMode", "TrySort", "TryGroup", "Theme", "DiscoverMode", "DiscoverCategory",
        "DiscoverCompareWeek", "DiscoverMacOnly", "DiscoverLight", "DiscoverIntroSeen", "StarsUser", "CheckEveryMinutes", "NotifyOfUpdates", "ScanFolders", "ScanHideUnlikely", "ScanLinks", "ScanDismissed",
        "ShowMenuBar", "KeepRunning", "StartInBackground", "StartPage", "ConfirmRemove", "CheckOnStart", "InstallUpdatesAutomatically", "DefaultPrereleases", "CheckSelf", "ParallelChecks", "InstallAfterAdding",
        "PreferredArch", "BackupsKept", "InstallFolder", "DownloadFolder", "KeepDownloads", "SafetyHints", "AccentHex", "Density", "InterfaceScale", "ReduceMotion", "SidebarCollapsed",
        "BackupFolder", "BackupEveryHours", "BackupKeep", "KeepSafetyCopies"]

    /// The saved ones among them. (Asked for from any thread.)
    nonisolated static func forBackup(_ defaults: UserDefaults) -> [JSONMember] {
        func json(_ v: Any) -> JSONValue? {
            switch v {
            case let n as NSNumber: return CFGetTypeID(n) == CFBooleanGetTypeID() ? .bool(n.boolValue) : .number(n.stringValue)
            case let s as String: return .string(s)
            case let a as [Any]: return .array(a.compactMap(json))
            case let d as [String: Any]: return .object(d.keys.sorted().compactMap { k in json(d[k]!).map { JSONMember(k, $0) } })
            default: return nil
            }
        }
        return backedUp.compactMap { key in defaults.object(forKey: key).flatMap(json).map { JSONMember(key, $0) } }
    }

    /// Takes over the preferences from a backup. Anything else in it is ignored, and so is a folder this Mac doesn't have.
    func restore(_ settings: [JSONMember]) {
        func plain(_ v: JSONValue) -> Any? {
            switch v {
            case .null: return nil
            case .bool(let b): return b
            case .number(let n): return Int(n) ?? Double(n)
            case .string(let s): return s
            case .array(let a): return a.compactMap(plain)
            case .object(let m): return Dictionary(m.compactMap { e in plain(e.value).map { (e.key, $0) } }, uniquingKeysWith: { $1 })
            }
        }
        for m in settings where Self.backedUp.contains(m.key) {
            guard let value = plain(m.value) else { continue }
            if ["InstallFolder", "DownloadFolder", "BackupFolder"].contains(m.key), let path = value as? String, !path.isEmpty {
                var isFolder: ObjCBool = false
                guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else { continue }
            }
            defaults.set(value, forKey: m.key)
        }
        adopt(ViewPrefs(defaults: defaults))
    }

    /// Shows what was just read from the saved preferences.
    private func adopt(_ fresh: ViewPrefs) {
        loading = true
        viewMode = fresh.viewMode; sort = fresh.sort; groupItems = fresh.groupItems; autoGroups = fresh.autoGroups; foldedSections = fresh.foldedSections; tryViewMode = fresh.tryViewMode; trySort = fresh.trySort
        tryGroup = fresh.tryGroup; appearance = fresh.appearance; discoverMode = fresh.discoverMode; discoverCategory = fresh.discoverCategory
        discoverCompareWeek = fresh.discoverCompareWeek; discoverMacOnly = fresh.discoverMacOnly; discoverLight = fresh.discoverLight; discoverIntroSeen = fresh.discoverIntroSeen; starsUser = fresh.starsUser
        checkEveryMinutes = fresh.checkEveryMinutes; notifyOfUpdates = fresh.notifyOfUpdates; showMenuBar = fresh.showMenuBar; keepRunning = fresh.keepRunning
        confirmRemove = fresh.confirmRemove; checkOnStart = fresh.checkOnStart; installUpdatesAutomatically = fresh.installUpdatesAutomatically
        defaultPrereleases = fresh.defaultPrereleases; parallelChecks = fresh.parallelChecks; installAfterAdding = fresh.installAfterAdding
        preferredArch = fresh.preferredArch; backupsKept = fresh.backupsKept; installFolder = fresh.installFolder; downloadFolder = fresh.downloadFolder
        keepDownloads = fresh.keepDownloads; markDownloaded = fresh.markDownloaded; verifyDownloads = fresh.verifyDownloads; checkProvenance = fresh.checkProvenance; useVirusTotal = fresh.useVirusTotal
        safetyHints = fresh.safetyHints; reduceMotion = fresh.reduceMotion; backupEveryHours = fresh.backupEveryHours; backupKeep = fresh.backupKeep
        accentHex = fresh.accentHex; density = fresh.density; interfaceScale = fresh.interfaceScale; sidebarCollapsed = fresh.sidebarCollapsed
        startPage = fresh.startPage; startInBackground = fresh.startInBackground; checkSelf = fresh.checkSelf; keepSafetyCopies = fresh.keepSafetyCopies
        scanFolders = fresh.scanFolders; scanHideUnlikely = fresh.scanHideUnlikely; scanLinks = fresh.scanLinks; scanDismissed = fresh.scanDismissed; backupFolder = fresh.backupFolder
        loading = false
    }

    private func save(_ key: String, _ value: Any) { if !loading { defaults.set(value, forKey: key) } }
}
