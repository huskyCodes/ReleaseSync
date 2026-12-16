import Foundation

/// What this Mac knows about an app ReleaseSync installed (or was told about). It belongs to this Mac, so it is not part of the synced library.
public struct InstallRecord: Codable, Equatable, Sendable {
    /// The app's key in the library (`github:owner/repo`).
    public var key: String
    /// The release tag it was installed from.
    public var version: String
    /// Where the app is, or the folder the source code is in; empty when the person only said it is installed.
    public var bundlePath: String
    public var bundleId: String?
    /// The version the app itself reports (CFBundleShortVersionString) when last looked at.
    public var bundleVersion: String?
    public var installedAt: Timestamp
    public var assetName: String
    public var sha256: String?
    public var signer: String?
    public var notarized: Bool?
    /// This is a folder of source code, not an app. (Optional, like the next one, so a list saved by an earlier version still opens.)
    public var isSource: Bool?
    /// What the checks found when it was installed, in one line.
    public var verifyNote: String?

    /// Where it is on this Mac is known (an app the person only marked as installed has no place).
    public var hasPlace: Bool { !bundlePath.isEmpty }

    public init(key: String, version: String, bundlePath: String, bundleId: String? = nil, bundleVersion: String? = nil, installedAt: Timestamp, assetName: String,
                sha256: String? = nil, signer: String? = nil, notarized: Bool? = nil, isSource: Bool? = nil, verifyNote: String? = nil) {
        self.key = key; self.version = version; self.bundlePath = bundlePath; self.bundleId = bundleId; self.bundleVersion = bundleVersion
        self.installedAt = installedAt; self.assetName = assetName; self.sha256 = sha256; self.signer = signer; self.notarized = notarized
        self.isSource = isSource; self.verifyNote = verifyNote
    }
}

/// The install records, kept in one small JSON file (never secrets). Writes are atomic, and a damaged file is set aside rather than lost.
public actor InstallStore {
    private let url: URL
    private var records: [String: InstallRecord] = [:]
    private var loaded = false

    public init(url: URL) { self.url = url }

    public static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("ReleaseSync", isDirectory: true).appendingPathComponent("installs.json")
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: url) else { return }
        if let list = try? JSONDecoder().decode([InstallRecord].self, from: data) {
            records = Dictionary(list.map { ($0.key, $0) }, uniquingKeysWith: { _, new in new })
        } else {
            // keep it for the person to look at; start fresh
            var aside = url.appendingPathExtension("damaged"), n = 2
            while FileManager.default.fileExists(atPath: aside.path) { aside = url.appendingPathExtension("damaged\(n)"); n += 1 }
            try? FileManager.default.moveItem(at: url, to: aside)
        }
    }

    public func all() -> [String: InstallRecord] { load(); return records }
    public func record(for key: String) -> InstallRecord? { load(); return records[key] }

    public func set(_ record: InstallRecord) throws { load(); records[record.key] = record; try save() }
    public func remove(_ key: String) throws { load(); records[key] = nil; try save() }

    /// Carries a record over to a new key (nothing happens when the new key already has one).
    public func rekey(from old: String, to new: String) throws {
        load()
        guard var record = records[old], records[new] == nil else { return }
        record.key = new
        records[old] = nil; records[new] = record
        try save()
    }

    // the folders the person chose for single apps, in a small file next to the records
    private var foldersURL: URL { url.deletingLastPathComponent().appendingPathComponent("install-folders.json") }
    public func folders() -> [String: String] { (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: foldersURL))) ?? [:] }
    public func setFolders(_ folders: [String: String]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(folders).write(to: foldersURL, options: .atomic)
    }

    private func save() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let list = records.values.sorted { $0.key < $1.key }
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(list).write(to: url, options: .atomic)
    }
}

/// Picking the app to install out of what a disk image or zip holds.
public enum InstallPlanner {
    /// The `.app` to install among the top-level items, or nil when there is none. One app: that one. Several: the one named like the project,
    /// else the one whose name contains it, else the first by name.
    public static func chooseApp(from names: [String], repo: String, displayName: String? = nil) -> String? {
        let apps = names.filter { $0.lowercased().hasSuffix(".app") && !$0.hasPrefix(".") }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        if apps.count <= 1 { return apps.first }
        func norm(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let wanted = [repo, displayName].compactMap { $0 }.map(norm).filter { !$0.isEmpty }
        func bare(_ n: String) -> String { norm(String(n.dropLast(4))) }
        if let exact = apps.first(where: { wanted.contains(bare($0)) }) { return exact }
        if let part = apps.first(where: { a in wanted.contains { bare(a).contains($0) || $0.contains(bare(a)) } }) { return part }
        return apps.first
    }

    /// The installer package to open among the top-level items, or nil.
    public static func choosePackage(from names: [String], repo: String, displayName: String? = nil) -> String? {
        let packages = names.filter { $0.lowercased().hasSuffix(".pkg") && !$0.lowercased().contains("uninstall") }
        return chooseApp(from: packages.map { String($0.dropLast(4)) + ".app" }, repo: repo, displayName: displayName).flatMap { hit in packages.first { $0.dropLast(4) == hit.dropLast(4) } }
    }

    /// What the folder for a project's source code is called. A name macOS would open as an app or another kind of package ("evil.app") gets a
    /// plain ending, so the folder is always just a folder.
    public static func sourceFolderName(_ repo: String) -> String {
        let name = safeName(repo)
        guard let dot = name.lastIndex(of: "."), ["app", "bundle", "pkg", "mpkg", "workflow", "action", "prefpane", "saver", "plugin", "kext", "framework", "qlgenerator", "wdgt", "service", "appex", "scptd", "xpc", "systemextension", "component", "driver", "download"]
            .contains(name[name.index(after: dot)...].lowercased()) else { return name }
        return name + " source"
    }

    /// One of the person's main folders, or a whole disk: source code gets its own folder inside it instead of being spread out in it.
    public static func isBroad(_ folder: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let path = folder.standardizedFileURL.path, home = home.standardizedFileURL.path
        if path == "/" || path == home || (path as NSString).deletingLastPathComponent == "/Volumes" { return true }
        return (path as NSString).deletingLastPathComponent == "/" || ["Desktop", "Documents", "Downloads", "Applications", "Library", "Movies", "Music", "Pictures", "Public", "Developer"].contains { path == home + "/" + $0 }
    }

    /// Whether this Mac is too old for an app that asks for `minimum` ("14.0").
    public static func needsNewerMac(minimum: String?, mac: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> Bool {
        let want = (minimum ?? "").split(separator: ".").map { Int($0) ?? 0 }
        guard let major = want.first else { return false }
        let minor = want.count > 1 ? want[1] : 0, patch = want.count > 2 ? want[2] : 0
        return (major, minor, patch) > (mac.majorVersion, mac.minorVersion, mac.patchVersion)
    }

    /// A file name safe to create on disk: nothing that could climb out of a folder, and no hidden characters that make a name read as another.
    public static func safeName(_ s: String) -> String {
        func hidden(_ c: Character) -> Bool { c.unicodeScalars.contains { $0.properties.generalCategory == .control || (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value) || $0.value == 0x200E || $0.value == 0x200F } }
        var out = s.map { c -> Character in "/\\:\0".contains(c) || c.isNewline || hidden(c) ? "_" : c }.reduce(into: "") { $0.append($1) }
        out = out.trimmingCharacters(in: .whitespaces)
        while out.hasPrefix(".") { out.removeFirst() }
        return out.isEmpty ? "download" : String(out.prefix(120))
    }
}

/// What is remembered about an earlier version of an app kept on this Mac, written next to it.
public struct BackupInfo: Codable, Equatable, Sendable {
    public var key: String
    /// The release tag it was installed from.
    public var version: String
    public var created: Timestamp
    /// The folder it was in.
    public var folder: String
    public var assetName: String
    /// For source code: the files that are ReleaseSync's (the copy may hold the person's own files too).
    public var files: [String]?
    public init(key: String, version: String, created: Timestamp, folder: String, assetName: String, files: [String]? = nil) {
        self.key = key; self.version = version; self.created = created; self.folder = folder; self.assetName = assetName; self.files = files
    }
}
