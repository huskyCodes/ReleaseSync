import Foundation
import Observation
import ReleaseSyncKit

/// The library on this Mac, and the optional syncing of it with other devices. The library is a file on this Mac (`LibraryStore`): ReleaseSync
/// works completely on its own, adding and changing apps needs no account, and syncing (a private Gist or a shared folder) only merges that
/// file with the copy on your other devices when you have turned it on in Settings.
@MainActor
@Observable
final class LibraryModel {
    enum Phase: Equatable { case loading, loaded }

    /// How syncing with other devices is going. `off` is the normal state of a new install.
    enum SyncState: Equatable {
        case off
        case syncing
        case idle
        case needsToken
        /// The synced library is locked; `wrong` is true when a passphrase was tried and didn't open it.
        case needsPassphrase(wrong: Bool)
        case failed(String)
        /// macOS wouldn't let this app use what it saved in the Keychain.
        case keychainBlocked(String)
    }

    /// Where and whether to sync, read when a sync starts (it comes from the person's settings).
    var syncConfig: () -> SyncConfig = { SyncConfig() }
    /// How this Mac is listed among the person's devices when syncing.
    var thisDevice = SyncDevice()
    /// What the local-network link says about the other devices, by their id in the sync file (docs/LAN-PRESENCE.md). In memory only; nothing
    /// fills it until the link exists.
    var peers: [String: PeerState] = [:]

    private(set) var phase: Phase = .loading
    private(set) var doc: SyncDoc?
    private(set) var syncState: SyncState = .off
    private(set) var lastSynced: Date?
    /// Showing made-up data (a debug launch option); nothing is saved or fetched.
    private(set) var isDemo = false

    // release data: what the sites say about each tracked app (latest version, notes, downloads), kept encrypted between runs
    private(set) var releases: [String: AppRelease] = [:]
    private(set) var isChecking = false
    private(set) var checkProgress: (done: Int, total: Int)?
    /// GitHub's allowance for requests, as of the last answer (shared with Discover).
    let meter: RateMeter
    private(set) var lastCheck: Date?
    private let client: SourceClient
    /// The client the model talks to GitHub with (tests look at it; adding a project uses it too).
    func releasesClientForTests() -> SourceClient { client }
    var sourceClient: SourceClient { client }
    private let releaseStore: ReleaseStore
    private var cacheLoaded = false

    let store: LibraryStore
    private let secrets: SecretStore
    /// What has been read from the Keychain this time the app is open ("nothing saved" is remembered too), so macOS asks once per item, not on every sync.
    private var cache: [String: String?] = [:]
    private let makeTransport: @Sendable (SyncConfig, String?) -> SyncTransport?
    private var syncTask: Task<Void, Never>?
    private var syncAgain = false
    /// When the file in the shared folder was last written, as of the last round.
    private var syncedFileDate: Date?
    /// Hears how many apps came in from the other devices.
    @ObservationIgnored var arrived: (Int) -> Void = { _ in }
    /// Hears which gist the library is kept in, once it has been found or made.
    @ObservationIgnored var foundGist: (String) -> Void = { _ in }

    static func standardTransport(_ config: SyncConfig, _ token: String?) -> SyncTransport? {
        switch config.mode {
        case .off: return nil
        case .gist: return token.map { GistTransport(token: $0, gistId: config.gistId) }
        case .folder: return config.folder.map { FolderTransport(file: syncFile(in: $0)) }
        }
    }

    /// The synced library in a shared folder: the same place on every kind of device (docs/SYNC-FORMAT.md).
    nonisolated static func syncFile(in folder: URL) -> URL {
        let file = folder.appendingPathComponent("ReleaseSync", isDirectory: true).appendingPathComponent("library.json"), fm = FileManager.default
        // the first Mac versions kept it under a name of their own, where the other devices never looked
        let old = folder.appendingPathComponent("releasesync-library.json")
        if !fm.fileExists(atPath: file.path), fm.fileExists(atPath: old.path) {
            try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.moveItem(at: old, to: file)
        }
        return file
    }

    init(secrets: SecretStore, store: LibraryStore,
         makeTransport: @escaping @Sendable (SyncConfig, String?) -> SyncTransport? = LibraryModel.standardTransport,
         client: SourceClient = SourceClient(), blobs: BlobStore? = nil, meter: RateMeter? = nil) {
        self.meter = meter ?? RateMeter()
        self.secrets = secrets
        self.store = store
        self.makeTransport = makeTransport
        self.client = client
        self.releaseStore = ReleaseStore(client: client, blobs: blobs)
    }

    /// A library to show without any account (made-up data).
    init(showing doc: SyncDoc, releases: [String: AppRelease] = [:], peers: [String: PeerState] = [:], secrets: SecretStore, meter: RateMeter? = nil) {
        self.peers = peers
        self.meter = meter ?? RateMeter(RateStatus(limit: 5000, remaining: 4962))
        self.secrets = secrets
        self.store = LibraryStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("ReleaseSyncDemo-\(UUID().uuidString)/library.json"))
        self.makeTransport = { _, _ in nil }
        self.client = SourceClient()
        self.releaseStore = ReleaseStore(client: client)
        self.releases = releases
        self.doc = doc
        self.phase = .loaded
        self.isDemo = true
    }

    var apps: [SyncApp] { doc?.apps ?? [] }
    var tryLater: [TryLaterItem] { doc?.tryLater ?? [] }
    var devices: [SyncDevice] {
        (doc?.devices.values).map { Array($0).sorted { $0.lastSeen > $1.lastSeen } } ?? []
    }
    var customGroups: [String] { doc?.customGroups ?? [] }

    /// Syncing with other devices is working right now.
    var isBusy: Bool { syncState == .syncing }
    /// Changes are possible (not in the demo).
    var canEdit: Bool { !isDemo && phase == .loaded }

    // MARK: the library on this Mac

    /// Opens the library saved on this Mac (an empty one the first time).
    func load() {
        guard !isDemo, doc == nil else { return }
        doc = store.load() ?? SyncDoc()
        phase = .loaded
        syncState = syncConfig().mode == .off ? .off : .idle
    }

    /// Applies a change and keeps it on this Mac at once; with syncing on, the other devices get it a few seconds later.
    /// Returns a problem in plain words, or nil. `change` says whether it did anything (nothing is saved when it didn't).
    @discardableResult
    func edit(_ change: (inout SyncDoc, Timestamp) -> Bool) async -> String? {
        if isDemo { return "This is a demo, so nothing is saved." }
        if doc == nil { load() }
        guard let before = doc else { return "Your library isn't ready yet." }
        var after = before
        guard change(&after, .now()) else { return nil }
        do { try store.save(after) } catch { return "Couldn't save your library: \(error.localizedDescription)" }
        doc = after
        scheduleSync()
        return nil
    }

    /// Puts an earlier library back, after keeping a copy of the one that is here now. Returns a problem in plain words, or nil.
    func restoreLibrary(_ earlier: SyncDoc) async -> String? {
        if let doc, !isDemo { store.makeCopyNow(doc) }
        return await edit { current, now in current = earlier.restored(over: current, now: now); return true }
    }

    // MARK: syncing with other devices (optional)

    private func scheduleSync() {
        guard syncConfig().mode != .off, !isDemo else { return }
        syncTask?.cancel()
        syncTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { await self?.sync() }
        }
    }

    /// Merges this Mac's library with the synced copy, both ways. Does nothing unless syncing is on.
    func sync() async {
        guard !isDemo else { return }
        if doc == nil { load() }
        let config = syncConfig()
        guard config.mode != .off else { syncState = .off; return }
        if syncState == .syncing { syncAgain = true; return }
        guard let sent = doc else { return }
        syncState = .syncing; syncedFileDate = await Self.fileDate(config)
        defer { if syncAgain { syncAgain = false; Task { await self.sync() } } }
        do {
            var token: String?
            if config.mode == .gist {
                guard let t = try await secret(SecretTarget.gitHubToken), !t.isEmpty else { syncState = .needsToken; return }
                token = t
                await client.setToken(t)
            }
            guard let transport = makeTransport(config, token) else { syncState = .failed(config.mode == .folder ? "Choose a folder to sync through (Settings, Data)." : "Add your GitHub token in Settings first."); return }
            // a passphrase that is set is always used, also when the synced copy is new or not locked yet: the library must never go out readable.
            // (Looking whether there is one doesn't make macOS ask anything, so people without one never get that second question.)
            var passphrase = cache[SecretTarget.syncPassphrase] ?? nil
            if cache[SecretTarget.syncPassphrase] == nil, try await isSaved(SecretTarget.syncPassphrase) {
                passphrase = try await secret(SecretTarget.syncPassphrase)
                guard passphrase?.isEmpty == false else { syncState = .needsPassphrase(wrong: false); return }
            }
            switch await attempt(transport, passphrase, sent) {
            case .success(let result):
                if let gist = transport as? GistTransport, let id = await gist.gistId, id != config.gistId { foundGist(id) }
                syncedFileDate = await Self.fileDate(config)
                // anything changed on this Mac while the round ran is merged back in rather than lost
                let current = doc ?? sent
                let merged = current == sent ? result.doc : SyncMerger.merge(result.doc, current, now: .now())
                doc = merged
                try? store.save(merged)
                lastSynced = Date()
                syncState = .idle
                if current != sent { scheduleSync() }
                let known = Set(current.apps.map(\.key)), new = merged.apps.filter { !known.contains($0.key) }.count
                if new > 0 { arrived(new) }
            case .failure(let error as SyncError) where error.kind == .passphrase:
                syncState = .needsPassphrase(wrong: !(passphrase ?? "").isEmpty)
            case .failure(let error):
                syncState = .failed(error.localizedDescription)
            }
        } catch {
            if let keychain = error as? KeychainError, keychain.isAccessDenied { syncState = .keychainBlocked(keychain.localizedDescription) }
            else { syncState = .failed(error.localizedDescription) }
        }
    }

    /// Picks up what other devices changed, `minutes` after the app opened: a shared folder is looked at every minute (it costs nothing while the file
    /// stays the same), a Gist every 15 minutes.
    func syncIfOthersMayHaveChanged(minutes: Int) async {
        guard !isDemo else { return }
        switch syncConfig().mode {
        case .off: return
        case .gist: if minutes % 15 == 0 { await sync() }
        case .folder: if minutes % 15 == 0 { await sync() } else if await Self.fileDate(syncConfig()) != syncedFileDate { await sync() }
        }
    }

    /// (Not asked on the main thread: a network folder can take its time to answer.)
    private static func fileDate(_ config: SyncConfig) async -> Date? {
        guard config.mode == .folder, let folder = config.folder else { return nil }
        return await Task.detached { (try? FileManager.default.attributesOfItem(atPath: syncFile(in: folder).path))?[.modificationDate] as? Date }.value
    }

    /// The old name for syncing, still used by the Check button.
    func refresh() async { await sync() }

    private func attempt(_ transport: SyncTransport, _ passphrase: String?, _ local: SyncDoc) async -> Result<SyncResult, Error> {
        do { return .success(try await SyncService.run(transport: transport, local: local, passphrase: passphrase, device: thisDevice, now: .now())) }
        catch { return .failure(error) }
    }

    /// The next check fetches everything again. What is known about the apps stays on screen until then.
    func clearUpdateCache() async { await releaseStore.forget() }

    /// How many apps are checked at the same time (from Settings).
    var checkConcurrency: () -> Int = { 4 }

    // MARK: release data

    /// Makes sure GitHub requests carry the saved token even before the library has been fetched (Discover can open first).
    func prepareClient() async {
        guard !isDemo, !(await client.hasToken), let token = try? await secret(SecretTarget.gitHubToken), !token.isEmpty else { return }
        await client.setToken(token)
    }

    /// Shows what was remembered from earlier runs straight away.
    func loadCachedReleases() async {
        guard !isDemo, !cacheLoaded else { return }
        cacheLoaded = true
        await releaseStore.load()
        releases = await releaseStore.all()
    }

    /// Looks for new releases of the apps in the library. Quick when nothing has changed: GitHub answers "not modified" and that costs
    /// nothing against its allowance. `manual` (the person pressed the button) looks at every app; otherwise recently checked ones are left alone.
    @discardableResult
    func checkForUpdates(manual: Bool) async -> CheckSummary? {
        guard !isDemo, doc != nil, !isChecking else { return nil }
        await prepareClient()
        await loadCachedReleases()
        let targets = apps.filter { !$0.hidden }.map(Self.target)
        isChecking = true
        checkProgress = (0, targets.count)
        defer { isChecking = false; checkProgress = nil }
        let summary = await releaseStore.check(targets, keep: Set(apps.map(\.key)), manual: manual, concurrency: checkConcurrency()) { [weak self] done, total in
            Task { @MainActor in self?.checkProgress = (done, total) }
        }
        releases = await releaseStore.all()
        await meter.update(from: client)
        lastCheck = Date()
        return summary
    }

    /// Stops the check that is under way.
    func cancelCheck() async { await releaseStore.stopChecking() }

    private static func target(_ a: SyncApp) -> CheckTarget {
        CheckTarget(key: a.key, source: a.source, owner: a.owner, repo: a.repo, includePrereleases: a.includePrereleases, trackSource: a.trackSource)
    }

    /// Looks at one app's releases right now (just added, or its own Check button), even while all the others are being checked.
    /// `fresh` first forgets what was known, for an app that now follows something else. Returns a problem in plain words, or nil.
    @discardableResult
    func checkApp(_ key: String, fresh: Bool = false) async -> String? {
        guard !isDemo, let app = apps.first(where: { $0.key == key }) else { return nil }
        await prepareClient()
        await loadCachedReleases()
        if fresh { await releaseStore.reset(key); releases[key] = nil }
        let result = await releaseStore.checkOne(Self.target(app))
        releases[key] = await releaseStore.entry(key)
        await meter.update(from: client)
        if case .failure(let error) = result { return releases[key]?.lastError ?? error.localizedDescription }
        return releases[key]?.lastError
    }

    // MARK: secrets (never read on the main thread: macOS may make the app wait while it asks permission)

    private func secret(_ target: String) async throws -> String? {
        if let hit = cache[target] { return hit }
        let secrets = self.secrets
        let value = try await Task.detached { try secrets.read(target) }.value
        cache[target] = .some(value)
        return value
    }

    private func isSaved(_ target: String) async throws -> Bool {
        let secrets = self.secrets
        return try await Task.detached { try secrets.exists(target) }.value
    }

    /// Whether something is saved. This looks at the Keychain item without opening it, so it never triggers a question.
    func hasSecret(_ target: String) async -> Bool {
        guard !isDemo else { return false }
        let secrets = self.secrets
        return await Task.detached { (try? secrets.exists(target)) ?? false }.value
    }

    /// Stores a secret in the Keychain. A token pasted with a stray space or line break at the end would be refused by GitHub,
    /// so tokens are trimmed; a passphrase is kept exactly as typed. Call `refresh()` afterwards.
    func save(_ secret: String, as target: String) async throws {
        let value = target == SecretTarget.syncPassphrase ? secret : secret.trimmingCharacters(in: .whitespacesAndNewlines)
        let secrets = self.secrets
        try await Task.detached { try secrets.write(target, value) }.value
        cache[target] = .some(value)
        if target == SecretTarget.gitHubToken { await client.setToken(value) }
    }

    func remove(_ target: String) async throws {
        let secrets = self.secrets
        try await Task.detached { try secrets.delete(target) }.value
        cache[target] = .some(nil)
        if target == SecretTarget.gitHubToken { await client.setToken(nil) }
    }
}
