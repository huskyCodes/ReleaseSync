import Foundation

/// An app found on this Mac, as far as matching it to a project needs.
public struct ScannedApp: Equatable, Sendable {
    public var name: String
    public var bundleId: String?
    public var version: String?
    public var path: String
    /// The address the app checks for updates (Sparkle's SUFeedURL), when it has one: it often names the project's GitHub page.
    public var updateFeed: String?
    /// Projects the app's own files point at: where its built-in updater looks, or a link in its Info.plist. The surest first.
    public var projects: [RepoRef]
    /// The project Homebrew's own data (already on this Mac) gives for exactly this app.
    public var homebrew: RepoRef?
    /// The project Homebrew gives for an app with the same file name. It may be another app, so it is only a guess.
    public var homebrewGuess: RepoRef?
    /// It came from the App Store, which keeps it up to date itself.
    public var fromAppStore: Bool

    public init(name: String, bundleId: String? = nil, version: String? = nil, path: String, updateFeed: String? = nil,
                projects: [RepoRef] = [], homebrew: RepoRef? = nil, homebrewGuess: RepoRef? = nil, fromAppStore: Bool = false) {
        self.name = name; self.bundleId = bundleId; self.version = version; self.path = path; self.updateFeed = updateFeed
        self.projects = projects; self.homebrew = homebrew; self.homebrewGuess = homebrewGuess; self.fromAppStore = fromAppStore
    }
}

/// Working out which project an app on this Mac comes from, without asking any website (the Mac counterpart of the Windows "Scan this PC" matching).
public enum AppMatcher {
    public enum Match: Equatable, Sendable {
        /// The app itself (or the list of well-known apps, or Homebrew's data) names this project.
        case feed(RepoRef)
        /// It is an app that is already in the library.
        case library(key: String)
    }

    /// Where the name of a project came from.
    public enum Origin: Equatable, Sendable { case app, known, homebrew }

    static func norm(_ s: String) -> String { invariantLower(s).filter { $0.isLetter || $0.isNumber } }

    /// The project named in an update address like `https://github.com/owner/repo/releases.atom`, or nil.
    public static func repo(inFeed feed: String?) -> RepoRef? {
        guard let feed, let url = URL(string: feed), url.scheme == "https", let host = url.host?.lowercased() else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        func github(_ owner: String, _ repo: String) -> RepoRef? { ForgeLinks.github(owner, repo) }
        switch host {
        case "github.com", "www.github.com", "raw.githubusercontent.com", "raw.github.com": return parts.count >= 2 ? github(parts[0], parts[1]) : nil
        case "cdn.jsdelivr.net": return parts.count >= 3 && parts[0] == "gh" ? github(parts[1], String(parts[2].prefix { $0 != "@" })) : nil
        default:
            // owner.github.io/repo/appcast.xml; a file right under owner.github.io says nothing about which project it is
            guard host.hasSuffix(".github.io"), parts.count >= 2, let owner = host.split(separator: ".").first else { return nil }
            return github(String(owner), parts[0])
        }
    }

    /// Where an Electron app's built-in updater looks (`Contents/Resources/app-update.yml`), when that is GitHub.
    public static func project(inElectronUpdater yaml: String) -> RepoRef? {
        var values: [String: String] = [:]
        for line in yaml.split(whereSeparator: \.isNewline) {
            guard !line.hasPrefix(" "), !line.hasPrefix("#"), let colon = line.firstIndex(of: ":") else { continue }
            values[String(line[..<colon])] = line[line.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'"))
        }
        guard values["provider"] == "github", (values["host"] ?? "github.com") == "github.com", let owner = values["owner"], let repo = values["repo"] else { return nil }
        return ForgeLinks.github(owner, repo)
    }

    /// Projects linked from an app's Info.plist, apart from the parts that describe file types (those link to the pages of file formats).
    public static func projects(inInfoPlist plist: [String: Any]) -> [RepoRef] {
        var found: [RepoRef] = []
        func look(_ value: Any) {
            switch value {
            case let s as String: found += [repo(inFeed: s)].compactMap { $0 } + ForgeLinks.find(in: s)
            case let list as [Any]: list.forEach(look)
            case let dict as [String: Any]:
                for key in dict.keys.sorted() where !["UTExportedTypeDeclarations", "UTImportedTypeDeclarations", "CFBundleDocumentTypes"].contains(key) { look(dict[key]!) }
            default: break
            }
        }
        look(plist)
        // building blocks that apps mention, not the apps themselves
        return found.filter { !["sparkle-project", "electron"].contains($0.owner.lowercased()) }
    }

    /// The project an app comes from, when something certain names it. `except` holds keys the person said are not this app.
    public static func project(of app: ScannedApp, except: Set<String> = []) -> (ref: RepoRef, origin: Origin)? {
        func allowed(_ ref: RepoRef?) -> RepoRef? { ref.flatMap { except.contains($0.key) ? nil : $0 } }
        if let ref = allowed(app.bundleId.flatMap { KnownApps.project(of: $0) }) { return (ref, .known) }
        for ref in [repo(inFeed: app.updateFeed)] + app.projects { if let ref = allowed(ref) { return (ref, .app) } }
        if let ref = allowed(app.homebrew) { return (ref, .homebrew) }
        return nil
    }

    /// The best match for an app among the library's apps (`library`: key, repo name, display name), or nil.
    public static func match(_ app: ScannedApp, library: [(key: String, repo: String, displayName: String?)], except: Set<String> = []) -> Match? {
        let ref = project(of: app, except: except)?.ref
        if let ref, library.contains(where: { $0.key == ref.key }) { return .library(key: ref.key) }
        let name = norm(app.name.hasSuffix(".app") ? String(app.name.dropLast(4)) : app.name)
        let named = name.isEmpty ? nil : library.first { !except.contains($0.key) && (norm($0.repo) == name || ($0.displayName.map(norm) ?? "") == name) }
        // the same name from another owner is another project; from the same owner it is one project with its downloads kept in a second repository
        if let ref { return named.map { $0.key.hasPrefix(invariantLower("\(ref.source):\(ref.owner)/")) } == true ? .library(key: named!.key) : .feed(ref) }
        return named.map { .library(key: $0.key) }
    }

    // MARK: guessing (the person always has the last word)

    /// "Tool 2.1 (beta)" becomes "Tool" for searching.
    public static func cleanName(_ display: String) -> String {
        var s = display.hasSuffix(".app") ? String(display.dropLast(4)) : display
        for (pattern, with) in [(#"\(.*?\)|\[.*?\]"#, " "), (#"(?i)\bfor mac(os)?\b"#, " "), (#"\s+v?\d+([._-]\d+)*.*$"#, ""), (#"\s+"#, " ")] {
            s = s.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    public struct Guess: Equatable, Sendable {
        public var info: RepoInfo
        /// The name matches and so does who makes it. Otherwise only the name does, and many projects share a name.
        public var likely: Bool
        public init(info: RepoInfo, likely: Bool) { self.info = info; self.likely = likely }
    }

    /// The search results that could be this app, best first. (The scoring of the Windows app; the maker is read from the app's identifier.)
    public static func guesses(for app: ScannedApp, from results: [RepoInfo], except: Set<String> = []) -> [Guess] {
        let name = norm(cleanName(app.name))
        guard name.count >= 3 else { return [] }
        let idParts = (app.bundleId ?? "").split(separator: ".").map(String.init), maker = norm(app.bundleId ?? "")
        let site = idParts.count >= 3 ? "\(idParts[1]).\(idParts[0])".lowercased() : nil
        let scored = results.compactMap { r -> (RepoInfo, Int)? in
            let repo = norm(r.name), owner = norm(r.ownerLogin)
            var score = repo == name ? 70 : (repo.count >= 4 && name.count >= 4 && (repo.contains(name) || name.contains(repo)) ? 45 : 0)
            guard score > 0, r.stars >= 15, !except.contains(SyncApp.makeKey(source: r.source, owner: r.ownerLogin, repo: r.name)) else { return nil }
            let host = r.homepage.flatMap(URL.init(string:))?.host?.lowercased()
            if (owner.count > 2 && maker.contains(owner)) || (site != nil && host != nil && (host == site || host!.hasSuffix("." + site!))) { score += 35 }
            if r.stars >= 500 { score += 5 }
            if ["Swift", "Objective-C"].contains(r.language) || r.topics.contains("macos") { score += 10 }
            return (r, score)
        }
        return scored.enumerated().sorted { $0.element.1 != $1.element.1 ? $0.element.1 > $1.element.1 : $0.offset < $1.offset }
            .map { Guess(info: $0.element.0, likely: $0.element.1 >= 105) }
    }

    /// Apps from the App Store and from big companies, which aren't worth looking up on GitHub.
    public static func isUnlikely(_ app: ScannedApp) -> Bool {
        let id = (app.bundleId ?? "").lowercased()
        return app.fromAppStore || ["com.microsoft.", "com.adobe.", "com.google.", "com.apple.", "us.zoom.", "com.logi", "com.autodesk.", "com.parallels.", "com.vmware."].contains { id.hasPrefix($0) }
    }
}

/// Finding links to projects in free text.
public enum ForgeLinks {
    // the host must not be part of a longer name: gist.github.com and api.github.com are not project pages
    private static let link = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9.-])(?:www\.)?(?:(?:github\.com|codeberg\.org)[/:][A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+|gitlab\.com[/:][A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)+)"#, options: .caseInsensitive)
    private static let notOwners: Set<String> = ["sponsors", "orgs", "settings", "topics", "marketplace", "features", "about", "apps", "users", "login", "collections", "enterprise", "search", "explore"]

    /// A GitHub project, if both names are ones GitHub could have given out.
    static func github(_ owner: String, _ repo: String) -> RepoRef? {
        guard !notOwners.contains(owner.lowercased()), owner.range(of: "^[A-Za-z0-9][A-Za-z0-9-]*$", options: .regularExpression) != nil else { return nil }
        let name = repo.lowercased().hasSuffix(".git") ? String(repo.dropLast(4)) : repo
        guard name.range(of: "^[A-Za-z0-9_.-]+$", options: .regularExpression) != nil, name != ".", name != ".." else { return nil }
        return RepoRef(source: "github", owner: owner, repo: name)
    }

    /// Every GitHub, GitLab and Codeberg project linked in `text`, in the order they appear.
    public static func find(in text: String) -> [RepoRef] {
        link.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { m in
            guard let r = Range(m.range, in: text) else { return nil }
            var s = String(text[r])
            while s.hasSuffix(".") { s.removeLast() }       // the end of a sentence
            let host = s.prefix { $0 != "/" && $0 != ":" }
            guard let ref = RepoRef.parse("https://" + host + "/" + s.dropFirst(host.count + 1)), !ref.source.hasPrefix("unknown"), !notOwners.contains(ref.owner.lowercased()) else { return nil }
            return ref
        }
    }
}

extension RepoRef {
    /// The key this project has in the library.
    public var key: String { SyncApp.makeKey(source: source, owner: owner, repo: repo) }
}

/// What Homebrew already knows on this Mac: its downloaded list of apps says where each one comes from. Only files are read; `brew` isn't run and
/// nothing is fetched. Without Homebrew there is simply nothing to read.
public enum HomebrewCasks {
    /// Fills in `homebrew` and `homebrewGuess` for the apps that Homebrew lists. `data` is one of its saved lists (`cask.jws.json` or `packages.*.jws.json`).
    public static func annotate(_ apps: inout [ScannedApp], with data: Data) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let payload = (root["payload"] as? String)?.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: payload) else { return }
        let casks: [[String: Any]] = (list as? [[String: Any]]) ?? ((list as? [String: Any])?["casks"] as? [String: Any])?.sorted { $0.key < $1.key }.compactMap { $0.value as? [String: Any] } ?? []
        var byFile: [String: [Int]] = [:]
        for (i, app) in apps.enumerated() { byFile[(app.path as NSString).lastPathComponent.lowercased(), default: []].append(i) }

        for cask in casks {
            guard let artifacts = (cask["raw_artifacts"] ?? cask["artifacts"]) as? [Any] else { continue }
            let hits = Set(appFiles(artifacts)).flatMap { byFile[$0] ?? [] }
            guard !hits.isEmpty, let ref = project(of: cask) else { continue }
            let words = Set(strings(in: artifacts).flatMap { $0.split(separator: "/").map(String.init) })
            for i in hits {
                // its uninstall steps name the app's identifier, or a settings file called after it
                let id = apps[i].bundleId ?? ""
                if !id.isEmpty, words.contains(id) || words.contains(id + ".plist") { apps[i].homebrew = apps[i].homebrew ?? ref }
                else { apps[i].homebrewGuess = apps[i].homebrewGuess ?? ref }
            }
        }
    }

    private static func project(of cask: [String: Any]) -> RepoRef? {
        let url = cask["url"] as? String ?? (cask["url_args"] as? [Any])?.first as? String
        return AppMatcher.repo(inFeed: url) ?? AppMatcher.repo(inFeed: cask["homepage"] as? String)
    }

    /// The names an app ends up with in the Applications folder, in lower case. (`{"app": ["X.app"]}`, or `[":app", ["X.app"]]` in newer lists.)
    private static func appFiles(_ artifacts: [Any]) -> [String] {
        artifacts.flatMap { a -> [String] in
            let part: Any? = (a as? [String: Any])?["app"] ?? ((a as? [Any]).flatMap { $0.first as? String == ":app" ? $0 : nil })
            return part.map(strings(in:))?.filter { $0.hasSuffix(".app") }.map { ($0 as NSString).lastPathComponent.lowercased() } ?? []
        }
    }

    private static func strings(in value: Any) -> [String] {
        if let s = value as? String { return [s] }
        if let list = value as? [Any] { return list.flatMap(strings(in:)) }
        if let dict = value as? [String: Any] { return dict.values.flatMap(strings(in:)) }
        return []
    }
}
