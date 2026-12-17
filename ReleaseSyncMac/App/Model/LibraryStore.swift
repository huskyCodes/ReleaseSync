import Foundation
import ReleaseSyncKit

/// The library on this Mac: your apps, groups, notes and Try later list, kept in one file in Application Support. It is the library itself, not
/// a cache: ReleaseSync works completely on its own, and syncing with other devices (when you turn it on) merges into this file.
/// The file holds no secrets. A few recent copies are kept beside it so a damaged file can be repaired.
final class LibraryStore: @unchecked Sendable {
    let url: URL
    private let fm = FileManager.default
    private let lock = NSLock()
    static let copiesKept = 10
    static let copyEvery: TimeInterval = 12 * 3600
    /// Whether dated copies are made by themselves (from Settings). Copies asked for by hand are always made.
    var automaticCopies: () -> Bool = { true }
    /// The ordinary settings that go into each copy, beside the library.
    var settings: () -> [JSONMember] = { [] }
    /// Set when the library file was damaged or gone and an earlier copy took its place: what to tell the person.
    private(set) var repairNote: String?

    init(url: URL) { self.url = url }

    static func standard() -> LibraryStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return LibraryStore(url: base.appendingPathComponent("ReleaseSync", isDirectory: true).appendingPathComponent("library.json"))
    }

    var folder: URL { url.deletingLastPathComponent() }
    var copiesFolder: URL { folder.appendingPathComponent("Safety copies", isDirectory: true) }

    /// The saved library, or nil when there isn't one yet. A damaged file is set aside and the newest good safety copy is used instead.
    func load() -> SyncDoc? {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: url) else {
            let copy = newestGoodCopy()
            if copy != nil { repairNote = "Your library file was missing, so ReleaseSync put back its newest safety copy." }
            return copy
        }
        if let text = String(data: data, encoding: .utf8), let doc = try? SyncDoc(text: text) { return doc }
        let aside = url.appendingPathExtension("damaged")
        try? fm.removeItem(at: aside)
        try? fm.moveItem(at: url, to: aside)
        let copy = newestGoodCopy()
        repairNote = copy != nil ? "Your library file was damaged, so ReleaseSync put back its newest safety copy. The damaged file was kept in the data folder."
                                 : "Your library file was damaged and there was no safety copy to put back, so the library is empty. The damaged file was kept in the data folder."
        return copy
    }

    private func newestGoodCopy() -> SyncDoc? {
        for copy in copies() { if let saved = read(copy) { return saved.library } }
        return nil
    }

    func save(_ doc: SyncDoc) throws {
        lock.lock(); defer { lock.unlock() }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(doc.text().utf8).write(to: url, options: .atomic)
        if automaticCopies() { copyIfDue(doc) }
    }

    // MARK: safety copies

    struct Copy: Identifiable, Equatable { let url: URL; let date: Date; var id: URL { url } }

    func copies() -> [Copy] {
        let items = (try? fm.contentsOfDirectory(at: copiesFolder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return items.filter { $0.pathExtension == "json" }
            .map { Copy(url: $0, date: (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            .sorted { $0.date > $1.date }
    }

    private func copyIfDue(_ doc: SyncDoc, force: Bool = false) {
        let existing = copies()
        if !force, let newest = existing.first, Date().timeIntervalSince(newest.date) < Self.copyEvery { return }
        try? fm.createDirectory(at: copiesFolder, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let target = copiesFolder.appendingPathComponent("library-\(stamp).json")
        try? Data(LibraryBackup(library: doc, settings: settings()).text().utf8).write(to: target, options: .atomic)
        for old in copies().dropFirst(Self.copiesKept) { try? fm.removeItem(at: old.url) }
    }

    /// Makes a copy now (before a big import, say).
    func makeCopyNow(_ doc: SyncDoc) { lock.lock(); defer { lock.unlock() }; copyIfDue(doc, force: true) }

    /// The library and the settings as they were in `copy`.
    func read(_ copy: Copy) -> LibraryBackup? { (try? String(contentsOf: copy.url, encoding: .utf8)).flatMap(LibraryBackup.init(text:)) }
}

/// How this library is kept in step with other devices. Off until the person sets it up.
struct SyncConfig: Equatable, Sendable {
    enum Mode: String, Sendable, CaseIterable { case off, gist, folder }
    var mode = Mode.off
    var folder: URL?
    var gistId: String?
}
