import Foundation

/// A backup of the Mac app: the library, and beside it the person's ordinary settings. (Which settings go in is up to the app; secrets never do.)
/// Backups of the first Mac versions held the library alone, and are still read.
public struct LibraryBackup: Equatable, Sendable {
    public static let format = "releasesync-mac-backup"

    public var library: SyncDoc
    public var settings: [JSONMember]

    public init(library: SyncDoc, settings: [JSONMember] = []) { self.library = library; self.settings = settings }

    public func text() -> String {
        JSONWriter.write(.object([JSONMember("Format", .string(Self.format)), JSONMember("Version", .int(1)), JSONMember("Library", library.json), JSONMember("Settings", .object(settings))]))
    }

    /// Nil when it isn't a backup, or was made by a newer version that keeps more than this one knows.
    public init?(text: String) {
        guard let v = try? JSONParser.parse(Self.withoutMark(text)), case .object = v else { return nil }
        let wrapped = (try? v.string("Format")) == Self.format
        if wrapped, ((try? v.int("Version")) ?? 0) ?? 0 != 1 { return nil }
        guard let body = wrapped ? v.member("Library") : v, let doc = try? SyncDoc(json: body), doc.version <= SyncDoc.supportedVersion else { return nil }
        library = doc
        settings = wrapped ? (try? v.object("Settings")) ?? [] : []
    }

    /// The library in a backup made by ReleaseSync for Windows, from the files inside it. What is installed on that PC isn't part of it.
    public static func windows(apps: String, tryLater: String?, settings: String?) -> SyncDoc? {
        guard case .array(let list)? = try? JSONParser.parse(withoutMark(apps)) else { return nil }
        var doc = SyncDoc(), seen = Set<String>()
        for item in list {
            guard var app = try? SyncApp(json: item), !app.owner.isEmpty, !app.repo.isEmpty else { continue }
            app.key = SyncApp.makeKey(source: app.source, owner: app.owner, repo: app.repo)
            if seen.insert(app.key).inserted { doc.apps.append(app) }
        }
        doc.apps = doc.apps.sortedOrdinal { $0.key }
        if let tryLater, case .array(let list)? = try? JSONParser.parse(withoutMark(tryLater)) {
            var known = Set<String>()
            doc.tryLater = list.compactMap { try? TryLaterItem(json: $0) }.filter { !$0.owner.isEmpty && !$0.repo.isEmpty && known.insert($0.key).inserted }.sortedOrdinal { $0.key }
        }
        if let settings, let v = try? JSONParser.parse(withoutMark(settings)) {
            for name in (try? v.stringList("CustomGroups")) ?? [] { _ = LibraryEdits.addGroup(name, in: &doc, now: .now()) }
        }
        return doc
    }

    /// Windows programs may start a file with an invisible mark.
    private static func withoutMark(_ text: String) -> String { text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text }
}

extension SyncDoc {
    /// This earlier library put back in place of `current`. Everything in it counts as changed now, and what it doesn't have counts as deleted now,
    /// so the next sync passes the restored library on instead of undoing it.
    public func restored(over current: SyncDoc, now: Timestamp) -> SyncDoc {
        var out = self
        out.version = max(version, current.version); out.updatedAt = now; out.devices = current.devices
        out.tombstones = current.tombstones.merging(tombstones) { max($0, $1) }
        for i in out.apps.indices { out.apps[i].modifiedAt = now; out.tombstones[out.apps[i].key] = nil }
        for i in out.tryLater.indices { out.tryLater[i].modifiedAt = now; out.tombstones[SyncMerger.laterKey(out.tryLater[i])] = nil }
        out.groupStamps = [:]
        for name in out.customGroups { out.groupStamps[name] = now; out.tombstones[SyncMerger.groupKey(name)] = nil }
        let apps = Set(out.apps.map(\.key)), later = Set(out.tryLater.map(\.key)), groups = Set(out.customGroups.map(SyncMerger.groupKey))
        for a in current.apps where !apps.contains(a.key) { out.tombstones[a.key] = now }
        for t in current.tryLater where !later.contains(t.key) { out.tombstones[SyncMerger.laterKey(t)] = now }
        for g in current.customGroups where !groups.contains(SyncMerger.groupKey(g)) { out.tombstones[SyncMerger.groupKey(g)] = now }
        return out
    }
}
