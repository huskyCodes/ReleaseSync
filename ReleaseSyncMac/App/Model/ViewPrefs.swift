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

    static let librarySorts = ["Name", "Recently updated", "Recently added", "Status"]
    static let trySorts: [(name: String, key: String)] = [("Recently saved", "recent"), ("Oldest first", "oldest"), ("Name A–Z", "name"), ("Most stars", "stars"), ("Type", "type")]

    private let defaults: UserDefaults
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
    /// How often to look for new versions while the app is open; 0 is never.
    var checkEveryHours = 6 { didSet { save("CheckEveryHours", checkEveryHours) } }
    /// Tell the person once about each new version.
    var notifyOfUpdates = true { didSet { save("NotifyOfUpdates", notifyOfUpdates) } }
    var discoverIntroSeen = false { didSet { save("DiscoverIntroSeen", discoverIntroSeen) } }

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
    var confirmRemove = true { didSet { save("ConfirmRemove", confirmRemove) } }

    // Updates
    var checkOnStart = true { didSet { save("CheckOnStart", checkOnStart) } }
    /// Install every update as soon as it is found (each app can also be set on its own).
    var installUpdatesAutomatically = false { didSet { save("InstallUpdatesAutomatically", installUpdatesAutomatically) } }
    var defaultPrereleases = false { didSet { save("DefaultPrereleases", defaultPrereleases) } }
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
    var reduceMotion = false { didSet { save("ReduceMotion", reduceMotion) } }

    // Backups
    var backupFolder = "" { didSet { save("BackupFolder", backupFolder) } }
    /// 0 is off; otherwise a backup this often while ReleaseSync is open.
    var backupEveryDays = 0 { didSet { save("BackupEveryDays", backupEveryDays) } }
    var backupKeep = 10 { didSet { save("BackupKeep", backupKeep) } }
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
        checkEveryHours = [0, 1, 3, 6, 12, 24].contains(defaults.object(forKey: "CheckEveryHours") as? Int ?? 6) ? (defaults.object(forKey: "CheckEveryHours") as? Int ?? 6) : 6
        notifyOfUpdates = defaults.object(forKey: "NotifyOfUpdates") as? Bool ?? true
        syncMode = SyncConfig.Mode(rawValue: defaults.string(forKey: "SyncMode") ?? "") ?? .off
        syncFolderPath = defaults.string(forKey: "SyncFolder") ?? ""
        syncGistId = defaults.string(forKey: "SyncGistId") ?? ""
        deviceName = defaults.string(forKey: "DeviceName") ?? ""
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
        reduceMotion = flag("ReduceMotion", false)
        backupFolder = defaults.string(forKey: "BackupFolder") ?? ""; backupEveryDays = [0, 1, 7].contains(defaults.object(forKey: "BackupEveryDays") as? Int ?? 0) ? (defaults.object(forKey: "BackupEveryDays") as? Int ?? 0) : 0
        backupKeep = number("BackupKeep", 10, 1...100)
        lastBackup = (defaults.object(forKey: "LastBackup") as? Double).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
        scanFolders = defaults.stringArray(forKey: "ScanFolders") ?? []; scanHideUnlikely = flag("ScanHideUnlikely", true)
        scanLinks = defaults.dictionary(forKey: "ScanLinks") as? [String: String] ?? [:]; scanDismissed = defaults.dictionary(forKey: "ScanDismissed") as? [String: [String]] ?? [:]
        MacAssets.Arch.override = Self.arch(preferredArch)
        loading = false
    }

    var syncConfig: SyncConfig {
        SyncConfig(mode: syncMode, folder: syncFolderPath.isEmpty ? nil : URL(fileURLWithPath: syncFolderPath, isDirectory: true), gistId: syncGistId.trimmingCharacters(in: .whitespaces).isEmpty ? nil : syncGistId)
    }

    /// Puts every preference back to how a new install has it. (The library, the token and the sync setup are not touched.)
    func resetPreferences() {
        let keep = ["SyncMode", "SyncFolder", "SyncGistId", "DeviceName", "DeviceId", "BackupFolder", "LanPairs", "FindMyDevices", "UpdatesTold", "ScanLinks", "ScanDismissed"]
        for key in defaults.dictionaryRepresentation().keys where !keep.contains(key) && !key.hasPrefix("Apple") && !key.hasPrefix("NS") { defaults.removeObject(forKey: key) }
        let fresh = ViewPrefs(defaults: defaults)
        loading = true
        viewMode = fresh.viewMode; sort = fresh.sort; groupItems = fresh.groupItems; autoGroups = fresh.autoGroups; foldedSections = fresh.foldedSections; tryViewMode = fresh.tryViewMode; trySort = fresh.trySort
        tryGroup = fresh.tryGroup; appearance = fresh.appearance; discoverMode = fresh.discoverMode; discoverCategory = fresh.discoverCategory
        discoverCompareWeek = fresh.discoverCompareWeek; discoverMacOnly = fresh.discoverMacOnly; discoverLight = fresh.discoverLight; discoverIntroSeen = fresh.discoverIntroSeen
        checkEveryHours = fresh.checkEveryHours; notifyOfUpdates = fresh.notifyOfUpdates; showMenuBar = fresh.showMenuBar; keepRunning = fresh.keepRunning
        confirmRemove = fresh.confirmRemove; checkOnStart = fresh.checkOnStart; installUpdatesAutomatically = fresh.installUpdatesAutomatically
        defaultPrereleases = fresh.defaultPrereleases; parallelChecks = fresh.parallelChecks; installAfterAdding = fresh.installAfterAdding
        preferredArch = fresh.preferredArch; backupsKept = fresh.backupsKept; installFolder = fresh.installFolder; downloadFolder = fresh.downloadFolder
        keepDownloads = fresh.keepDownloads; markDownloaded = fresh.markDownloaded; verifyDownloads = fresh.verifyDownloads; checkProvenance = fresh.checkProvenance; useVirusTotal = fresh.useVirusTotal
        safetyHints = fresh.safetyHints; reduceMotion = fresh.reduceMotion; backupEveryDays = fresh.backupEveryDays; backupKeep = fresh.backupKeep
        scanFolders = fresh.scanFolders; scanHideUnlikely = fresh.scanHideUnlikely
        loading = false
    }

    private func save(_ key: String, _ value: Any) { if !loading { defaults.set(value, forKey: key) } }
}
