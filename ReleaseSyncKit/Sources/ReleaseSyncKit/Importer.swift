import Foundation

/// Reading a list of projects out of whatever the person gives: a ReleaseSync export, an Obtainium export, or any text with links or
/// owner/repo lines. The same rules as `Importer` in ReleaseSync.Core, and it takes GitLab and Codeberg links too.
public enum Importer {
    public struct Entry: Equatable, Sendable {
        /// Where the project lives, as in the library: `github`, `gitlab`, `codeberg`, or a self-hosted site from a ReleaseSync backup.
        public var source = "github"
        public var owner: String
        public var repo: String
        public var name: String?
        public var group: String?
        public var prereleases: Bool
        /// The key the project has in the library.
        public var key: String { SyncApp.makeKey(source: source, owner: owner, repo: repo) }
    }

    public struct Result: Equatable, Sendable {
        public var entries: [Entry] = []
        /// Entries in a file that don't link to a project ReleaseSync can follow.
        public var skipped = 0
        public init() {}
    }

    public static func parse(_ text: String) -> Result {
        var result = Result()
        var seen = Set<String>()
        func add(_ ref: RepoRef, name: String? = nil, group: String? = nil, pre: Bool = false) {
            let repo = ref.repo.lowercased().hasSuffix(".git") ? String(ref.repo.dropLast(4)) : ref.repo
            let entry = Entry(source: ref.source, owner: ref.owner, repo: repo, name: name, group: group, prereleases: pre)
            if seen.insert(entry.key).inserted { result.entries.append(entry) }
        }

        let trimmed = text.drop { $0.isWhitespace || $0 == "\u{FEFF}" }       // Windows programs may start a file with an invisible mark
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("["), let data = String(trimmed).data(using: .utf8), let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed, .json5Allowed]) {
            var apps: [Any]?
            if let array = root as? [Any] { apps = array }
            else if let object = root as? [String: Any], let list = object["apps"] as? [Any] { apps = list }
            if let apps {
                for el in apps {
                    guard let el = el as? [String: Any], let url = el["url"] as? String, url.contains("://") || url.contains("."), let ref = project(url, source: el["source"] as? String) else { result.skipped += 1; continue }
                    var pre = (el["includePrereleases"] as? Bool) == true
                    var group = el["group"] as? String
                    if group == nil, let cats = el["categories"] as? [Any], let first = cats.first as? String { group = first }
                    if let extra = el["additionalSettings"] {
                        let inner: [String: Any]? = (extra as? [String: Any]) ?? (extra as? String).flatMap { $0.data(using: .utf8) }.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                        if (inner?["includePrereleases"] as? Bool) == true { pre = true }
                    }
                    add(ref, name: el["name"] as? String, group: group, pre: pre)
                }
                return result
            }
        }

        for line in trimmed.split(whereSeparator: \.isNewline) {
            let links = ForgeLinks.find(in: String(line))
            links.forEach { add($0) }
            let l = line.trimmingCharacters(in: .whitespaces)
            if links.isEmpty, !l.lowercased().contains("github.com"), let ref = RepoRef.parse(l), ref.source == "github" { add(ref) }
        }
        return result
    }

    /// The project a link in a file points at. A self-hosted site is taken only when the file says what kind of site it is, as our own backups do.
    private static func project(_ url: String, source: String?) -> RepoRef? {
        guard let ref = RepoRef.parse(url) else { return nil }
        guard ref.source.hasPrefix("unknown:") else { return ref }
        let host = ref.source.dropFirst("unknown:".count)
        guard let source, source == "forgejo:" + host || source == "gitlab:" + host, SourceClient.isUsableHost(String(host)) else { return nil }
        let path = (ref.fullPath ?? "\(ref.owner)/\(ref.repo)").split(separator: "/").map(String.init)
        return RepoRef(source: source, owner: path.dropLast().joined(separator: "/"), repo: path.last!)
    }

    /// An export of the library the Windows app can read back: `{ format, version, exported, apps: [{ url, name, group, includePrereleases }] }`.
    /// (For a self-hosted site there is a `source` as well, because its address alone doesn't say what kind of site it is.)
    public static func exportJSON(_ apps: [SyncApp], exported: Timestamp = .now()) -> String {
        var list: [JSONValue] = []
        for a in apps {
            var m = [JSONMember("url", .string(RepoRef.urlFor(source: a.source, owner: a.owner, repo: a.repo))), JSONMember("name", .string(isBlank(a.displayName) ? a.repo : a.displayName!))]
            if let g = a.group, !g.isEmpty { m.append(JSONMember("group", .string(g))) }
            m.append(JSONMember("includePrereleases", .bool(a.includePrereleases)))
            if a.source.contains(":") { m.append(JSONMember("source", .string(a.source))) }
            list.append(.object(m))
        }
        return JSONWriter.write(.object([JSONMember("format", .string("releasesync")), JSONMember("version", .int(1)), JSONMember("exported", exported.json), JSONMember("apps", .array(list))]))
    }

    public static func exportLinks(_ apps: [SyncApp]) -> String { apps.map { RepoRef.urlFor(source: $0.source, owner: $0.owner, repo: $0.repo) }.joined(separator: "\n") }
}
