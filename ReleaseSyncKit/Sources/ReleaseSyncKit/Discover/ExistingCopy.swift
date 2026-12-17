import Foundation

/// Finding the copy of a project's app that is already on this Mac, so adding it doesn't install a second one.
public enum ExistingCopy {
    private static func norm(_ s: String) -> String { invariantLower(s).filter { $0.isLetter || $0.isNumber } }

    /// Words that say what something is for, not what it is called: "alt-tab-macos" is AltTab, and "desktop" alone names nothing.
    private static let filler: Set<String> = ["macos", "mac", "osx", "app", "apps", "desktop", "client", "clients", "universal", "arm64", "aarch64", "x64", "x86", "amd64", "intel", "silicon", "apple", "darwin",
                                              "release", "releases", "setup", "installer", "gui", "ui", "browser", "main", "latest", "stable", "portable"]

    private static func words(_ s: String) -> [String] { s.split { !$0.isLetter && !$0.isNumber }.map(String.init) }

    /// Names the app could have: the repository's name, and what its Mac downloads are called before the version number.
    static func names(_ info: RepoInfo, downloads: [AssetInfo]) -> Set<String> {
        var out = Set<String>()
        func add(_ parts: [String]) {
            let n = norm(parts.filter { !filler.contains($0.lowercased()) }.joined())
            if n.count >= 3 { out.insert(n) }
        }
        add(words(info.name))
        if !filler.contains(norm(info.name)), norm(info.name).count >= 3 { out.insert(norm(info.name)) }
        for d in downloads {
            let stem = d.name.lowercased().hasSuffix(".app.zip") ? String(d.name.dropLast(8)) : (d.name as NSString).deletingPathExtension
            let parts = words(stem)
            add(Array(parts.prefix { p in !(p.first!.isNumber || (p.lowercased().hasPrefix("v") && p.dropFirst().first?.isNumber == true)) }))
        }
        return out
    }

    /// The app among `apps` that is this project's, or nil. An update address (or, as in Scan Mac, the app's own files, the list of
    /// well-known apps or Homebrew's data) naming the project settles it; otherwise the app's name or the end
    /// of its bundle id has to be the project's name. An app whose update address names another project is never taken for this one.
    public static func find(_ info: RepoInfo, downloads: [AssetInfo], among apps: [ScannedApp]) -> ScannedApp? {
        let key = SyncApp.makeKey(source: info.source, owner: info.ownerLogin, repo: info.name)
        func feedKey(_ a: ScannedApp) -> String? { AppMatcher.repo(inFeed: a.updateFeed).map { SyncApp.makeKey(source: $0.source, owner: $0.owner, repo: $0.repo) } }
        if let sure = apps.first(where: { feedKey($0) == key }) ?? apps.first(where: { AppMatcher.project(of: $0)?.ref.key == key }) { return sure }
        let names = names(info, downloads: downloads)
        let rest = apps.filter { feedKey($0) == nil }
        func fileName(_ a: ScannedApp) -> String { norm((((a.path as NSString).lastPathComponent) as NSString).deletingPathExtension) }
        return rest.first { names.contains(norm($0.name)) || names.contains(fileName($0)) }
            ?? rest.first { a in a.bundleId.flatMap { $0.split(separator: ".").last }.map { names.contains(norm(String($0))) } ?? false }
    }
}
