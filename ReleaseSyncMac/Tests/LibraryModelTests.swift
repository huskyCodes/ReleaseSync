import ReleaseSyncKit
import Security
import XCTest
@testable import ReleaseSync

final class MemorySecrets: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: String] = [:]
    private(set) var reads: [String] = []
    var denyReads = false
    func exists(_ target: String) throws -> Bool { lock.lock(); defer { lock.unlock() }; return items[target] != nil }
    func read(_ target: String) throws -> String? {
        lock.lock(); defer { lock.unlock() }
        reads.append(target)
        if denyReads { throw KeychainError(status: errSecAuthFailed) }
        return items[target]
    }
    func write(_ target: String, _ secret: String) throws { lock.lock(); items[target] = secret; lock.unlock() }
    func delete(_ target: String) throws { lock.lock(); items[target] = nil; lock.unlock() }
}

/// A library file in a temporary folder of its own.
func temporaryStore() -> LibraryStore { LibraryStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("RSTests-\(UUID().uuidString)/library.json")) }

/// A shared file that can be read but not written.
actor ReadOnlyTransport: SyncTransport {
    nonisolated var description: String { "read-only" }
    let text: String?
    init(text: String?) { self.text = text }
    func read() async throws -> String? { text }
    func write(_ t: String) async throws { throw SyncError(.general, "GitHub is not reachable.") }
}

@MainActor
final class LibraryModelTests: XCTestCase {
    static func library() -> SyncDoc {
        var d = SyncDoc()
        var a = SyncApp(); a.key = "github:fake/one"; a.owner = "fake"; a.repo = "one"
        var t = TryLaterItem(); t.owner = "fake"; t.repo = "later"
        d.apps = [a]; d.tryLater = [t]
        d.devices["d1"] = SyncDevice(id: "d1", name: "Example PC", platform: "Windows", appVersion: "1.9.1", lastSeen: Timestamp.now())
        return d
    }

    /// A library on this Mac holding `doc` (empty when nil), syncing through `transport` when `mode` isn't off.
    func model(_ doc: SyncDoc? = nil, secrets: MemorySecrets = MemorySecrets(), transport: SyncTransport = MemoryTransport(), mode: SyncConfig.Mode = .off) throws -> LibraryModel {
        let store = temporaryStore()
        if let doc { try store.save(doc) }
        let m = LibraryModel(secrets: secrets, store: store, makeTransport: { config, _ in config.mode == .off ? nil : transport })
        m.syncConfig = { SyncConfig(mode: mode) }
        m.thisDevice = SyncDevice(id: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", name: "Example Mac", platform: "Mac", appVersion: "0.1")
        m.load()
        return m
    }

    func withToken() throws -> MemorySecrets { let s = MemorySecrets(); try s.write(SecretTarget.gitHubToken, "fake-token"); return s }

    // MARK: on its own

    func testANewInstallWorksStraightAwayWithNoAccountNoTokenAndNoNetwork() async throws {
        let secrets = MemorySecrets(), transport = MemoryTransport()
        let m = try model(secrets: secrets, transport: transport)
        XCTAssertEqual(m.phase, .loaded); XCTAssertEqual(m.syncState, .off); XCTAssertTrue(m.apps.isEmpty); XCTAssertTrue(m.canEdit)
        let problem = await m.edit { LibraryEdits.addApp(source: "github", owner: "fake", repo: "one", in: &$0, now: $1) }
        XCTAssertNil(problem)
        await m.sync()
        let reads = await transport.reads
        XCTAssertEqual(reads, 0, "syncing is off, so nothing is asked of anybody")
        XCTAssertTrue(secrets.reads.isEmpty, "and the Keychain isn't touched")
        let again = LibraryModel(secrets: MemorySecrets(), store: m.store); again.load()
        XCTAssertEqual(again.apps.map(\.key), ["github:fake/one"], "still there the next time the app opens")
    }

    func testAChangeThatDoesNothingSavesNothingAndDemoNeverSaves() async throws {
        let m = try model(Self.library())
        let before = try Data(contentsOf: m.store.url)
        let problem = await m.edit { LibraryEdits.setFavorite("github:fake/one", false, in: &$0, now: $1) }
        XCTAssertNil(problem); XCTAssertEqual(try Data(contentsOf: m.store.url), before)
        let demo = LibraryModel(showing: Self.library(), secrets: MemorySecrets())
        let refused = await demo.edit { LibraryEdits.setFavorite("github:fake/one", true, in: &$0, now: $1) }
        XCTAssertNotNil(refused); XCTAssertFalse(demo.apps[0].pinned)
    }

    func testAChangeThatCannotBeSavedIsNotShownAsSaved() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("RSTests-\(UUID().uuidString)")
        try Data().write(to: folder)                     // a file where the folder should be, so saving must fail
        let m = LibraryModel(secrets: MemorySecrets(), store: LibraryStore(url: folder.appendingPathComponent("library.json"))); m.load()
        let problem = await m.edit { LibraryEdits.addApp(source: "github", owner: "fake", repo: "one", in: &$0, now: $1) }
        XCTAssertTrue(problem?.contains("Couldn't save") == true); XCTAssertTrue(m.apps.isEmpty)
    }

    func testADamagedLibraryFileIsRepairedFromTheNewestCopyAndKeptAside() throws {
        let store = temporaryStore()
        try store.save(Self.library())                   // the first save also makes a safety copy
        XCTAssertEqual(store.copies().count, 1)
        try Data("{ broken".utf8).write(to: store.url)
        XCTAssertEqual(store.load()?.apps.map(\.key), ["github:fake/one"]); XCTAssertTrue(store.repairNote?.contains("safety copy") == true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.url.appendingPathExtension("damaged").path))
    }

    // MARK: syncing, when it is on

    func testSyncingMergesBothWaysAndListsThisMac() async throws {
        var other = Self.library(); var b = SyncApp(); b.key = "github:fake/two"; b.owner = "fake"; b.repo = "two"; other.apps = [b]
        let transport = MemoryTransport(text: other.text())
        let m = try model(Self.library(), secrets: try withToken(), transport: transport, mode: .gist)
        await m.sync()
        XCTAssertEqual(m.syncState, .idle); XCTAssertEqual(m.apps.map(\.key), ["github:fake/one", "github:fake/two"]); XCTAssertNotNil(m.lastSynced)
        let text = await transport.text
        let shared = try SyncDoc(text: try XCTUnwrap(text))
        XCTAssertEqual(shared.apps.count, 2); XCTAssertEqual(shared.devices["bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"]?.name, "Example Mac"); XCTAssertEqual(shared.devices["d1"]?.name, "Example PC")
        XCTAssertEqual(m.store.load()?.apps.count, 2, "and the result is kept on this Mac")
    }

    func testAProblemWithSyncingNeverTouchesTheLibrary() async throws {
        let m = try model(Self.library(), secrets: try withToken(), transport: ReadOnlyTransport(text: nil), mode: .gist)
        await m.sync()
        XCTAssertEqual(m.syncState, .failed("GitHub is not reachable.")); XCTAssertEqual(m.apps.count, 1); XCTAssertEqual(m.phase, .loaded)
        let noToken = try model(Self.library(), mode: .gist)
        await noToken.sync()
        XCTAssertEqual(noToken.syncState, .needsToken); XCTAssertEqual(noToken.apps.count, 1)
        let folder = LibraryModel(secrets: MemorySecrets(), store: temporaryStore()); folder.syncConfig = { SyncConfig(mode: .folder) }; folder.load()
        await folder.sync()
        guard case .failed(let why) = folder.syncState else { return XCTFail() }
        XCTAssertTrue(why.contains("folder"), "no folder chosen yet")
    }

    func testALockedSyncedLibraryAsksForThePassphraseOnlyThen() async throws {
        let pass = "fake passphrase for tests", secrets = try withToken()
        let transport = MemoryTransport(text: try SyncCrypto.encrypt(Self.library().text(), passphrase: pass))
        let m = try model(secrets: secrets, transport: transport, mode: .gist)
        await m.sync()
        XCTAssertEqual(m.syncState, .needsPassphrase(wrong: false))
        try await m.save("wrong", as: SecretTarget.syncPassphrase); await m.sync()
        XCTAssertEqual(m.syncState, .needsPassphrase(wrong: true))
        try await m.save(pass, as: SecretTarget.syncPassphrase); await m.sync()
        XCTAssertEqual(m.syncState, .idle); XCTAssertEqual(m.apps.count, 1)
        let text = await transport.text
        XCTAssertTrue(SyncCrypto.isEncrypted(try XCTUnwrap(text)), "it stays locked")
        let open = try withToken(), plain = try model(secrets: open, transport: MemoryTransport(text: Self.library().text()), mode: .gist)
        await plain.sync()
        XCTAssertEqual(open.reads, [SecretTarget.gitHubToken], "an unlocked library never asks about a passphrase")
    }

    func testASavedPassphraseIsAlwaysUsedAlsoAfterARestart() async throws {
        for there in [nil, Self.library().text()] {                                 // nothing synced yet, or a copy that isn't locked
            let secrets = try withToken(); try secrets.write(SecretTarget.syncPassphrase, "fake passphrase for tests")
            let transport = MemoryTransport(text: there)
            let m = try model(Self.library(), secrets: secrets, transport: transport, mode: .gist)
            await m.sync()
            XCTAssertEqual(m.syncState, .idle)
            let text = await transport.text
            XCTAssertTrue(SyncCrypto.isEncrypted(try XCTUnwrap(text)), "the library must never go out readable when a passphrase is set")
        }
    }

    func testAPassphraseThatMayNotBeReadStopsTheSync() async throws {
        let secrets = MemorySecrets(); try secrets.write(SecretTarget.syncPassphrase, "fake passphrase for tests"); secrets.denyReads = true
        let transport = MemoryTransport(), m = try model(Self.library(), secrets: secrets, transport: transport, mode: .folder)
        await m.sync()
        guard case .keychainBlocked = m.syncState else { return XCTFail("\(m.syncState)") }
        let writes = await transport.writes
        XCTAssertEqual(writes, 0)
    }

    func testTheSharedFileIsWhereTheOtherDevicesLook() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("RSTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: folder) }
        try Data("early".utf8).write(to: folder.appendingPathComponent("releasesync-library.json"))
        let file = LibraryModel.syncFile(in: folder)
        XCTAssertEqual(file.path, folder.appendingPathComponent("ReleaseSync/library.json").path)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "early", "what the first Mac versions wrote moves along")
        try Data("stray".utf8).write(to: folder.appendingPathComponent("releasesync-library.json"))
        XCTAssertEqual(try String(contentsOf: LibraryModel.syncFile(in: folder), encoding: .utf8), "early", "and never replaces what is there")
    }

    func testChangesFromOtherDevicesArePickedUpAndTold() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("RSTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: folder) }
        let m = LibraryModel(secrets: MemorySecrets(), store: temporaryStore()); m.load()
        m.syncConfig = { SyncConfig(mode: .folder, folder: folder) }
        var told: [Int] = []; m.arrived = { told.append($0) }
        await m.sync(); XCTAssertEqual(m.syncState, .idle)
        let first = m.lastSynced
        await m.syncIfOthersMayHaveChanged(minutes: 1)
        XCTAssertEqual(m.lastSynced, first, "the file is as it was, so nothing is done")
        let file = LibraryModel.syncFile(in: folder)
        try Data(Self.library().text().utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: file.path)
        await m.syncIfOthersMayHaveChanged(minutes: 2)
        XCTAssertEqual(m.apps.map(\.key), ["github:fake/one"]); XCTAssertEqual(told, [1])
    }

    func testARestoredLibrarySurvivesTheNextSync() async throws {
        let transport = MemoryTransport(), m = try model(Self.library(), secrets: try withToken(), transport: transport, mode: .gist)
        await m.sync()
        let earlier = try XCTUnwrap(m.doc)
        await m.edit { LibraryEdits.removeApp("github:fake/one", in: &$0, now: $1) }; await m.sync()
        XCTAssertTrue(m.apps.isEmpty)
        let problem = await m.restoreLibrary(earlier); await m.sync()
        XCTAssertNil(problem); XCTAssertEqual(m.apps.map(\.key), ["github:fake/one"])
        let text = await transport.text
        XCTAssertEqual(try SyncDoc(text: XCTUnwrap(text)).apps.count, 1)
    }

    func testDecliningTheKeychainQuestionIsSaidClearlyAndCanBeRetried() async throws {
        let secrets = try withToken(); secrets.denyReads = true
        let m = try model(Self.library(), secrets: secrets, mode: .gist)
        await m.sync()
        guard case .keychainBlocked(let message) = m.syncState else { return XCTFail("\(m.syncState)") }
        XCTAssertTrue(message.contains("Always Allow"))
        secrets.denyReads = false; await m.sync()
        XCTAssertEqual(m.syncState, .idle)
    }

    // MARK: secrets

    func testTokensAreTrimmedButPassphrasesAreNot() async throws {
        let secrets = MemorySecrets(), m = try model(secrets: secrets)
        try await m.save("  fake-token \n", as: SecretTarget.gitHubToken); try await m.save("  spaced  ", as: SecretTarget.syncPassphrase)
        XCTAssertEqual(try secrets.read(SecretTarget.gitHubToken), "fake-token"); XCTAssertEqual(try secrets.read(SecretTarget.syncPassphrase), "  spaced  ")
        var has = await m.sourceClient.hasToken
        XCTAssertTrue(has, "a new token counts straight away")
        try await m.remove(SecretTarget.gitHubToken)
        has = await m.sourceClient.hasToken
        XCTAssertFalse(has, "and a removed one stops being used")
    }

    func testCheckingWhatIsSavedNeverReadsIt() async throws {
        let secrets = try withToken(), m = try model(secrets: secrets)
        let saved = await m.hasSecret(SecretTarget.gitHubToken), notSaved = await m.hasSecret(SecretTarget.syncPassphrase)
        XCTAssertTrue(saved); XCTAssertFalse(notSaved); XCTAssertTrue(secrets.reads.isEmpty)
    }

    // MARK: release data

    func checkingModel(secrets: MemorySecrets, doc: SyncDoc, blobs: BlobStore? = nil, send: @escaping HTTPSend) -> LibraryModel {
        let store = temporaryStore(); try? store.save(doc)
        let m = LibraryModel(secrets: secrets, store: store, client: SourceClient(send: send), blobs: blobs); m.load()
        return m
    }

    static func twoApps() -> SyncDoc {
        var d = Self.library()
        var hidden = SyncApp(); hidden.key = "github:fake/hidden"; hidden.owner = "fake"; hidden.repo = "hidden"; hidden.hidden = true
        d.apps.append(hidden)
        return d
    }

    func testCheckingFillsInReleaseDataLeavesHiddenAppsAlone() async throws {
        let secrets = MemorySecrets(); try secrets.write(SecretTarget.gitHubToken, "fake-token")
        let asked = Asked()
        let m = checkingModel(secrets: secrets, doc: Self.twoApps()) { r in
            asked.add(r.url!.path)
            let rel = #"[{"tag_name":"v3.0","name":"Three","body":"Hi","prerelease":false,"draft":false,"published_at":"2026-01-01T00:00:00Z","assets":[{"name":"T.dmg","size":5,"browser_download_url":"https://e.test/T.dmg","download_count":1}]}]"#
            let body = r.url!.path.hasSuffix("/releases") ? rel : #"{"full_name":"fake/one","name":"one","description":"Does it","stargazers_count":9}"#
            return reply(200, body, headers: ["x-ratelimit-remaining": "4900", "x-ratelimit-limit": "5000", "etag": "\"x\""])
        }
        let summary = await m.checkForUpdates(manual: true)
        XCTAssertEqual(summary?.checked, 1, "the hidden app wasn't looked at")
        XCTAssertEqual(m.releases["github:fake/one"]?.latestTag, "v3.0")
        XCTAssertEqual(m.releases["github:fake/one"]?.meta?.description, "Does it")
        XCTAssertNil(m.releases["github:fake/hidden"])
        XCTAssertEqual(m.meter.status.remaining, 4900)
        XCTAssertFalse(m.isChecking); XCTAssertNil(m.checkProgress); XCTAssertNotNil(m.lastCheck)
        XCTAssertFalse(asked.paths.contains { $0.contains("hidden") })
        let problem = await m.checkApp("github:fake/hidden")
        XCTAssertNil(problem); XCTAssertEqual(m.releases["github:fake/hidden"]?.latestTag, "v3.0", "asked for by name, it is looked at")
        _ = await m.checkForUpdates(manual: true)
        XCTAssertNotNil(m.releases["github:fake/hidden"], "and a later check of the others doesn't forget it")
    }

    func testTheTokenIsUsableBeforeTheLibraryIsFetched() async throws {
        let secrets = MemorySecrets(); try secrets.write(SecretTarget.gitHubToken, "fake-token")
        let seen = Asked()
        let m = LibraryModel(secrets: secrets, store: temporaryStore(), client: SourceClient(send: { seen.add($0.value(forHTTPHeaderField: "Authorization") ?? "none"); return reply(200, "{}") }))
        await m.prepareClient()
        _ = try? await m.releasesClientForTests().repo(source: "github", owner: "a", repo: "b")
        XCTAssertEqual(seen.paths, ["Bearer fake-token"])
        let none = LibraryModel(secrets: MemorySecrets(), store: temporaryStore(), client: SourceClient(send: { _ in reply(200, "{}") }))
        await none.prepareClient()
        let hasToken = await none.releasesClientForTests().hasToken
        XCTAssertFalse(hasToken)
    }

    func testNothingIsCheckedWithoutALibraryOrInDemoMode() async throws {
        let calls = Asked()
        let m = LibraryModel(secrets: MemorySecrets(), store: temporaryStore(), client: SourceClient(send: { calls.add($0.url!.path); return reply(200, "[]") }))
        let none = await m.checkForUpdates(manual: true)
        XCTAssertNil(none)
        let demo = LibraryModel(showing: Self.library(), secrets: InMemorySecrets())
        let alsoNone = await demo.checkForUpdates(manual: true)
        XCTAssertNil(alsoNone)
        XCTAssertTrue(calls.paths.isEmpty)
    }

    func testWhatWasRememberedShowsStraightAway() async throws {
        var e = AppRelease(); e.latestTag = "v9.9"; e.lastChecked = .now()
        let blobs = MemoryBlobStore(data: try JSONEncoder().encode(["github:fake/one": e]))
        let m = LibraryModel(secrets: MemorySecrets(), store: temporaryStore(), client: SourceClient(send: { _ in XCTFail("no request needed"); return reply(500) }), blobs: blobs)
        await m.loadCachedReleases()
        XCTAssertEqual(m.releases["github:fake/one"]?.latestTag, "v9.9")
    }

    func testReleaseDataIsKeptForNextTime() async throws {
        let secrets = MemorySecrets(); try secrets.write(SecretTarget.gitHubToken, "fake-token")
        let blobs = MemoryBlobStore()
        let m = checkingModel(secrets: secrets, doc: Self.library(), blobs: blobs) { r in
            reply(200, r.url!.path.hasSuffix("/releases") ? #"[{"tag_name":"v1.2","prerelease":false,"draft":false,"published_at":"2026-01-01T00:00:00Z","assets":[]}]"# : "{}", headers: ["x-ratelimit-remaining": "4000"])
        }
        await m.checkForUpdates(manual: true)
        let saved = await blobs.saves
        XCTAssertEqual(saved, 1)
        let again = LibraryModel(secrets: MemorySecrets(), store: temporaryStore(), blobs: blobs)
        await again.loadCachedReleases()
        XCTAssertEqual(again.releases["github:fake/one"]?.latestTag, "v1.2")
    }
}

final class Asked: @unchecked Sendable {
    private let lock = NSLock(); private var list: [String] = []
    func add(_ p: String) { lock.lock(); list.append(p); lock.unlock() }
    var paths: [String] { lock.lock(); defer { lock.unlock() }; return list }
}


func reply(_ status: Int = 200, _ json: String = "{}", headers: [String: String] = [:]) -> HTTPReply { HTTPReply(status: status, headers: headers, body: Data(json.utf8)) }
