import Foundation
import ReleaseSyncKit

/// Copies of the library kept in a folder the person chooses (a NAS, iCloud Drive, an external drive…). The files hold the library only:
/// never the GitHub token, the passphrase or the VirusTotal key, which stay in the Keychain.
enum BackupService {
    static let prefix = "ReleaseSync-library-"

    static func files(in folder: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return items.filter { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == "json" }
            .sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
    }

    /// Writes a backup and deletes the oldest beyond `keep`. Only files this app made (by their name) are ever deleted.
    @discardableResult
    static func write(_ doc: SyncDoc, to folder: URL, keep: Int, now: Date = Date()) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd-HHmmss"; f.locale = Locale(identifier: "en_US_POSIX")
        let url = folder.appendingPathComponent(prefix + f.string(from: now) + ".json")
        try Data(doc.text().utf8).write(to: url, options: .atomic)
        for old in files(in: folder).dropFirst(max(1, keep)) { try? FileManager.default.removeItem(at: old) }
        return url
    }

    static func due(last: Date?, everyDays: Int, now: Date = Date()) -> Bool {
        guard everyDays > 0 else { return false }
        guard let last else { return true }
        return now.timeIntervalSince(last) >= Double(everyDays) * 86_400 - 60
    }

    /// A backup file read back: a library of this Mac app, or nil if it is something else (a Windows backup, a list of links…).
    static func library(from text: String) -> SyncDoc? {
        guard let doc = try? SyncDoc(text: text), !(doc.apps.isEmpty && doc.tryLater.isEmpty && doc.customGroups.isEmpty) else { return nil }
        return doc
    }
}
