import Foundation
import ReleaseSyncKit
import SwiftUI

/// Every model the screens use, built in one place: for the real app, for the demo (made-up data, nothing read or saved), and for tests.
/// The settings take effect here: models ask for a setting when they need it, so a change in Settings counts straight away.
@MainActor
struct AppModels {
    let prefs: ViewPrefs
    let library: LibraryModel
    let install: InstallModel
    let add: AddModel
    let details: RepoDetailsModel
    let discover: DiscoverModel
    let scan: ScanModel
    let importer: ImportModel
    let scheduler: UpdateScheduler
    let lan: LanModel
    let toasts: Toasts
    let activity: ActivityLog
    let nav: Navigator
    let actions: AppActions

    /// The real app.
    static func live() -> AppModels {
        let keychain = KeychainSecretStore(), client = SourceClient(), meter = RateMeter(), prefs = ViewPrefs(), toasts = Toasts(), activity = ActivityLog()
        let library = LibraryModel(secrets: keychain, store: .standard(), client: client, blobs: EncryptedFileBlobStore(url: EncryptedFileBlobStore.defaultURL("releases.cache"), secrets: keychain), meter: meter)
        let installer = MacInstaller()
        installer.settings = { [prefs] in
            var chosen = await MainActor.run { prefs.installerSettings() }
            if await MainActor.run(body: { prefs.useVirusTotal }) { chosen.virusTotalKey = try? await Task.detached { try keychain.read(SecretTarget.virusTotalKey) }.value }
            return chosen
        }
        installer.buildRecords = { [library] owner, repo, sha in
            await library.prepareClient()
            return await client.attestations(owner: owner, repo: repo, sha256: sha)
        }
        let discover = DiscoverModel(client: client, prefs: prefs, meter: meter, blobs: EncryptedFileBlobStore(url: EncryptedFileBlobStore.defaultURL("discover.cache"), secrets: keychain),
                                     starBlobs: EncryptedFileBlobStore(url: EncryptedFileBlobStore.defaultURL("stars.cache"), secrets: keychain))
        let models = AppModels(prefs: prefs, library: library, install: InstallModel(installer: installer, log: activity, toasts: toasts), discover: discover, scan: ScanModel(),
                         lan: LanModel(secrets: LanPairSecrets(store: keychain)), toasts: toasts, activity: activity)
        models.add.findApps = {
            let folders = ScanModel.standardFolders + prefs.scanFolders.map { URL(fileURLWithPath: $0, isDirectory: true) }
            return await Task.detached(priority: .userInitiated) { ScanModel.findApps(in: folders) }.value
        }
        return models
    }

    /// Made-up data to look at. Nothing is read from this Mac, saved or fetched.
    static func demo() -> AppModels {
        let prefs = ViewPrefs(defaults: UserDefaults(suiteName: "ReleaseSyncDemo-" + UUID().uuidString)!), toasts = Toasts(), activity = ActivityLog()
        #if DEBUG
        let library = LibraryModel(showing: DemoLibrary.make(), releases: DemoLibrary.releases(), peers: DemoLibrary.peers(), secrets: InMemorySecrets())
        DemoLibrary.fill(activity)
        return AppModels(prefs: prefs, library: library, install: InstallModel(showing: DemoLibrary.installs(), log: activity, toasts: toasts),
                         discover: DiscoverModel(showing: DemoLibrary.discover(), client: SourceClient(), prefs: prefs, meter: RateMeter(RateStatus(limit: 5000, remaining: 4962))),
                         scan: ScanModel(showing: DemoLibrary.scan()), lan: DemoLibrary.lan(), toasts: toasts, activity: activity)
        #else
        return blank()
        #endif
    }

    /// An empty app that touches nothing outside a temporary folder (the host of the unit tests).
    static func blank() -> AppModels {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ReleaseSyncBlank-" + UUID().uuidString, isDirectory: true)
        let prefs = ViewPrefs(defaults: UserDefaults(suiteName: "ReleaseSyncBlank-" + UUID().uuidString)!), toasts = Toasts(), activity = ActivityLog(), secrets = InMemorySecrets()
        let offline = SourceClient(send: { _ in throw URLError(.notConnectedToInternet) })
        let library = LibraryModel(secrets: secrets, store: LibraryStore(url: root.appendingPathComponent("library.json")), client: offline)
        return AppModels(prefs: prefs, library: library, install: InstallModel(showing: [:], log: activity, toasts: toasts), discover: DiscoverModel(client: offline, prefs: prefs, meter: library.meter),
                         scan: ScanModel(folders: []), lan: LanModel(defaults: UserDefaults(suiteName: "ReleaseSyncBlank-" + UUID().uuidString)!, secrets: LanPairSecrets(store: secrets)), toasts: toasts, activity: activity)
    }

    init(prefs: ViewPrefs, library: LibraryModel, install: InstallModel, discover: DiscoverModel, scan: ScanModel, lan: LanModel, toasts: Toasts, activity: ActivityLog, nav: Navigator? = nil) {
        self.prefs = prefs; self.library = library; self.install = install; self.discover = discover; self.scan = scan; self.lan = lan; self.toasts = toasts; self.activity = activity
        self.nav = nav ?? Navigator()
        actions = AppActions(library: library, install: install, prefs: prefs, toasts: toasts, log: activity, nav: self.nav)
        add = AddModel(library: library, install: install, toasts: toasts, log: activity)
        details = RepoDetailsModel(library: library, toasts: toasts)
        scan.connect(library: library, install: install, prefs: prefs, toasts: toasts, log: activity)
        importer = ImportModel(library: library, install: install, add: add, scan: scan, toasts: toasts, log: activity)
        scheduler = UpdateScheduler(library: library, install: install, prefs: prefs, log: activity, toasts: toasts)
        library.syncConfig = { prefs.syncConfig }
        library.checkConcurrency = { prefs.parallelChecks }
        library.thisDevice = DeviceIdentity.make(name: prefs.deviceName.isEmpty ? Host.current().localizedName : prefs.deviceName)
        install.trustUnsigned = { [library] key in await library.edit { LibraryEdits.setTrustUnsigned(key, true, in: &$0, now: $1) } }
        install.releaseFiles = { [library] key, tag in
            let info = library.releases[key], listed = info?.releases.first { $0.tag == tag }?.assets ?? []
            return listed.isEmpty && tag == info?.latestTag ? info?.assets ?? [] : listed
        }
        library.store.automaticCopies = { [defaults = prefs.defaults] in defaults.object(forKey: "KeepSafetyCopies") as? Bool ?? true }     // (asked for from any thread)
        library.store.settings = { [defaults = prefs.defaults] in ViewPrefs.forBackup(defaults) }
        library.foundGist = { prefs.syncGistId = $0 }
        add.installAfterAdding = { prefs.installAfterAdding }
        add.newAppsIncludePrereleases = { prefs.defaultPrereleases }
        wireDiscovery()
    }

    /// Searching, a project's details and adding it are separate models that hand over to each other.
    private func wireDiscovery() {
        let (add, details, discover, nav, prefs, library, toasts, activity) = (add, details, discover, nav, prefs, library, toasts, activity)
        add.showsHints = { prefs.safetyHints }
        details.showsHints = { prefs.safetyHints }
        add.showPage = { nav.show($0) }
        add.showApp = { nav.open($0) }
        add.searchDiscover = { [weak discover] in discover?.search($0, for: $1) }
        add.showOwner = { [weak discover] in discover?.showOwner(source: $0, login: $1) }
        add.opened = { [weak details] in details?.close() }
        add.picked = { [weak discover] in if discover?.choosingFor != nil { discover?.backToBrowse(); nav.show(.scan) } }        // back to the app it was picked for
        actions.showDetails = { [weak details, weak library] app in
            var info = RepoInfo()
            info.source = app.source; info.ownerLogin = app.owner; info.name = app.repo; info.fullName = app.fullName
            info.avatarUrl = library?.releases[app.key]?.meta?.avatarUrl
            Task { await details?.open(info) }
        }
        actions.showDeveloper = { [weak discover] in discover?.showOwner(source: $0.source, login: $0.owner) }
        discover.prepare = { await library.prepareClient() }
        discover.showPage = { [weak add, weak details] in add?.close(); details?.close(); nav.closeDrawer(); nav.show(.discover) }
        discover.say = { toasts.show($0, $1) }
        discover.note = { activity.add($0, .success) }
    }
}

extension View {
    /// Gives a screen every model it may ask for.
    func models(_ m: AppModels) -> some View {
        environment(m.prefs).environment(m.library).environment(m.install).environment(m.add).environment(m.details).environment(m.discover).environment(m.scan).environment(m.importer)
            .environment(m.scheduler).environment(m.lan).environment(m.toasts).environment(m.activity).environment(m.nav).environment(m.actions)
    }
}
