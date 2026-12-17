import Foundation

/// Which files ReleaseSync put into a folder of source code, so updating or removing it touches only those and never the person's own files that
/// share the folder. It stays on this Mac. (The same idea as `InstallManifest` in ReleaseSync.Core.)
public struct InstallManifest: Sendable {
    private struct Saved: Codable { var key: String; var folder: String; var files: [String] }
    /// Where the lists are kept, one small file per app.
    public let store: URL
    public init(store: URL) { self.store = store }

    private func file(_ key: String) -> URL { store.appendingPathComponent(InstallPlanner.safeName(key) + ".json") }

    /// A plain path inside a folder, or nil for anything else (absolute, or with "..").
    static func clean(_ path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return path.isEmpty || parts.contains { $0.isEmpty || $0 == "." || $0 == ".." } ? nil : path
    }

    public func save(_ key: String, folder: URL, files: [String]) throws {
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        try JSONEncoder().encode(Saved(key: key, folder: folder.standardizedFileURL.path, files: files.compactMap(Self.clean).sorted())).write(to: file(key), options: .atomic)
    }

    /// The files recorded for this app in this folder, or nil when there is no list (or it was made for another folder).
    public func files(_ key: String, in folder: URL) -> [String]? {
        guard let data = try? Data(contentsOf: file(key)), let saved = try? JSONDecoder().decode(Saved.self, from: data), saved.key == key, saved.folder == folder.standardizedFileURL.path else { return nil }
        return saved.files.compactMap(Self.clean)
    }

    public func forget(_ key: String) { try? FileManager.default.removeItem(at: file(key)) }

    public func rekey(from old: String, to new: String) {
        guard let data = try? Data(contentsOf: file(old)), var saved = try? JSONDecoder().decode(Saved.self, from: data), saved.key == old else { return }
        saved.key = new
        if (try? JSONEncoder().encode(saved).write(to: file(new), options: .atomic)) != nil { forget(old) }
    }

    // MARK: the folder itself

    /// Every file and link under a folder, relative to it.
    public static func list(_ root: URL) -> [String] {
        guard let walker = FileManager.default.enumerator(atPath: root.path) else { return [] }
        var out: [String] = []
        while let path = walker.nextObject() as? String {
            if walker.fileAttributes?[.type] as? FileAttributeType != .typeDirectory { out.append(path) }
        }
        return out.sorted()
    }

    private static func type(_ url: URL) -> FileAttributeType? { (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType }

    /// The place of `path` in `root`, or nil when a link on the way there would lead somewhere else.
    private static func place(_ path: String, in root: URL) -> URL? {
        guard let path = clean(path) else { return nil }
        var url = root
        for part in path.split(separator: "/").dropLast() {
            url.appendPathComponent(String(part))
            if let t = type(url), t != .typeDirectory { return nil }
        }
        return root.appendingPathComponent(path)
    }

    public struct Change: Equatable, Sendable {
        /// The files in the folder that are ReleaseSync's now.
        public var files: [String]
        /// Files of the person's own that were in the way and were left as they are.
        public var kept: Int
    }

    /// Brings `target` to the files in `source`: its files replace the ones ReleaseSync put there before (`previous`), ones that are no longer part
    /// of it go, and everything else in the folder stays, even when the new code has a file of the same name. What was there before is copied to
    /// `before` first, and put back when something goes wrong.
    public static func apply(_ source: URL, to target: URL, previous: [String], before: URL) throws -> Change {
        let fm = FileManager.default, mine = Set(previous), all = list(source)
        func copy(_ path: String, from: URL, to: URL) throws {
            let place = to.appendingPathComponent(path)
            try fm.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: from.appendingPathComponent(path), to: place)
        }
        let there = previous.filter { path in place(path, in: target).flatMap(type).map { $0 != .typeDirectory } ?? false }
        for path in there { try copy(path, from: target, to: before) }
        // decided before anything changes: a file that is there and isn't ReleaseSync's is the person's
        let incoming = all.filter { path in
            guard let to = place(path, in: target) else { return false }
            return type(to).map { mine.contains(path) && $0 != .typeDirectory } ?? true
        }
        do {
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            let wanted = Set(incoming)
            takeOut(there.filter { !wanted.contains($0) }, of: target)
            for path in incoming {
                let to = target.appendingPathComponent(path)
                if type(to) != nil { try fm.removeItem(at: to) }
                try copy(path, from: source, to: target)
            }
        } catch {
            takeOut(incoming, of: target)
            for path in there { try? copy(path, from: before, to: target) }
            throw error
        }
        return Change(files: incoming, kept: all.count - incoming.count)
    }

    /// Takes the listed files out of a folder (into `holder`, or away for good when that is nil), then the folders that are empty afterwards.
    /// Returns how many couldn't be taken out.
    @discardableResult
    public static func takeOut(_ files: [String], of root: URL, into holder: URL? = nil) -> Int {
        let fm = FileManager.default
        var failed = 0, folders = Set<String>()
        for path in files {
            guard let from = place(path, in: root), let t = type(from), t != .typeDirectory else { continue }
            do {
                if let holder {
                    let to = holder.appendingPathComponent(path)
                    try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.moveItem(at: from, to: to)
                } else { try fm.removeItem(at: from) }
                var dir = (path as NSString).deletingLastPathComponent
                while !dir.isEmpty { folders.insert(dir); dir = (dir as NSString).deletingLastPathComponent }
            } catch { failed += 1 }
        }
        for dir in folders.sorted(by: { $0.count > $1.count }) { rmdir(root.appendingPathComponent(dir).path) }      // only ever removes an empty folder
        return failed
    }
}
