import Foundation
import ReleaseSyncKit

/// Copies of the library and the settings kept in a folder the person chooses (a NAS, iCloud Drive, an external drive…). They never hold
/// the GitHub token, the passphrase or the VirusTotal key, which stay in the Keychain.
enum BackupService {
    static let prefix = "ReleaseSync-library-"

    static func files(in folder: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return items.filter { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == "json" }
            .sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
    }

    /// Writes a backup and deletes the oldest beyond `keep`. Only files this app made (by their name) are ever deleted.
    @discardableResult
    static func write(_ backup: LibraryBackup, to folder: URL, keep: Int, now: Date = Date()) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd-HHmmss"; f.locale = Locale(identifier: "en_US_POSIX")
        let url = folder.appendingPathComponent(prefix + f.string(from: now) + ".json")
        try Data(backup.text().utf8).write(to: url, options: .atomic)
        for old in files(in: folder).dropFirst(max(1, keep)) { try? FileManager.default.removeItem(at: old) }
        return url
    }

    /// What is in a file the person chose.
    enum Found: Sendable { case backup(LibraryBackup, fromWindows: Bool), list(String), unreadable }

    /// Reads a backup of this Mac app, one of the Windows app (a zip), or a list of projects in some other form.
    static func read(_ file: URL, runner: ProcessRunning = ProcessRunner()) async -> Found {
        let start = (try? FileHandle(forReadingFrom: file)).flatMap { h in defer { try? h.close() }; return try? h.read(upToCount: 2) }
        guard start != Data("PK".utf8) else {
            // only these files are read, straight from the zip: nothing in it is ever written to this Mac
            func content(_ name: String) async -> String? {
                guard let r = try? await runner.run("/usr/bin/unzip", ["-p", file.path, "library/" + name], timeout: 120), r.status == 0 else { return nil }
                return r.output
            }
            guard let apps = await content("apps.json"), let doc = LibraryBackup.windows(apps: apps, tryLater: await content("trylater.json"), settings: await content("settings.json")) else { return .unreadable }
            return .backup(LibraryBackup(library: doc), fromWindows: true)
        }
        guard let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size < 20_000_000, let text = try? String(contentsOf: file, encoding: .utf8) else { return .unreadable }
        guard let backup = LibraryBackup(text: text), !(backup.library.apps.isEmpty && backup.library.tryLater.isEmpty && backup.library.customGroups.isEmpty) else { return .list(text) }
        return .backup(backup, fromWindows: false)
    }

    /// Puts a backup back: its library, and its settings when it has them. What is here now is kept as a safety copy first.
    @MainActor static func restore(_ backup: LibraryBackup, to library: LibraryModel, _ prefs: ViewPrefs) async -> String? {
        if let problem = await library.restoreLibrary(backup.library) { return problem }
        if !backup.settings.isEmpty { prefs.restore(backup.settings) }
        return nil
    }
}
