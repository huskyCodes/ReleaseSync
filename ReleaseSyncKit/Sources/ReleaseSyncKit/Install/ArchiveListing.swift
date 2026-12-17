import Foundation

/// What an archive says it holds, read before anything is unpacked. The archive comes from the internet, so it is checked as if it were hostile:
/// nothing in it may land, or lead, outside the folder it is unpacked into.
public struct ArchiveListing: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        /// The first letter of the mode in a long listing: `-` a file, `d` a folder, `l` a link, `h` a second name for a file.
        public var type: Character
        public var name: String
        public var size: Int64
        /// Where a link points.
        public var target: String?
    }
    public var entries: [Entry]
    public var totalSize: Int64 { entries.reduce(0) { $0.addingReportingOverflow($1.size).overflow ? .max : $0 + $1.size } }

    private static let line = try! NSRegularExpression(pattern: #"^(\S)\S*\s+\d+\s+\d+\s+\d+\s+(\d+)\s+\S+\s+\S+\s+\S+ (.*)$"#)

    /// Reads `tar -tf` (one name per line) together with `tar --numeric-owner -tvf` (the long form of the same list). Both escape line breaks in
    /// names, and knowing the name makes the long form unambiguous. Nil when the two don't fit together.
    public init?(names: String, long: String) {
        let names = names.split(separator: "\n", omittingEmptySubsequences: true).map(String.init), lines = long.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard names.count == lines.count else { return nil }
        entries = []
        for (name, l) in zip(names, lines) {
            guard let m = Self.line.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)), let type = Range(m.range(at: 1), in: l), let size = Range(m.range(at: 2), in: l),
                  let rest = Range(m.range(at: 3), in: l), l[rest].hasPrefix(name) else { return nil }
            var tail = String(l[rest].dropFirst(name.count)), target: String?
            for arrow in [" -> ", " link to "] where tail.hasPrefix(arrow) { target = String(tail.dropFirst(arrow.count)); tail = "" }
            guard tail.isEmpty else { return nil }
            entries.append(Entry(type: l[type].first!, name: name, size: Int64(l[size]) ?? .max, target: target))
        }
    }

    /// Why this archive must not be unpacked, in plain words, or nil. `links` false leaves links to the caller (they are taken out of source code instead).
    public func problem(links: Bool = true) -> String? {
        for e in entries {
            let parts = e.name.split(separator: "/", omittingEmptySubsequences: true)
            if e.name.hasPrefix("/") || parts.contains("..") { return "This archive has a file that would land outside its own folder, so ReleaseSync didn't use it." }
            switch e.type {
            case "-", "d": break
            case "l": if links && Self.linkEscapes(e.target ?? "/", from: e.name) { return Self.linkProblem }
            case "h": if let t = e.target, t.hasPrefix("/") || t.split(separator: "/").contains("..") { return Self.linkProblem }
            default: return "This archive holds something that isn't a file or a folder, so ReleaseSync didn't use it."
            }
        }
        return nil
    }
    public static let linkProblem = "This download contains a link that points outside itself, so ReleaseSync didn't use it."

    /// Whether a link at `path` (relative to the folder everything must stay in) could lead out of that folder. Only leading ".."s are followed:
    /// one further on could pass through another link, where counting folders no longer says where it ends up.
    public static func linkEscapes(_ target: String, from path: String) -> Bool {
        if target.hasPrefix("/") || target.isEmpty { return true }
        let depth = path.split(separator: "/").filter { $0 != "." }.count - 1
        let parts = target.split(separator: "/").filter { $0 != "." }
        let up = parts.prefix { $0 == ".." }.count
        return up > depth || parts.dropFirst(up).contains("..")
    }
}
