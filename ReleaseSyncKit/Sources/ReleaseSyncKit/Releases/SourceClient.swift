import Foundation

/// Something went wrong reading a project from a site. The messages are plain, and the same as the Windows app's.
public struct SourceError: Error, Equatable, LocalizedError, Sendable {
    public var message: String
    public var status: Int
    /// The site's allowance for requests is used up: wait, or add a token.
    public var rateLimited: Bool
    public var errorDescription: String? { message }
    public init(_ message: String, status: Int = 0, rateLimited: Bool = false) { self.message = message; self.status = status; self.rateLimited = rateLimited }
}

/// GitHub's allowance, read from the headers of its answers. `remaining` is -1 until GitHub has said.
public struct RateStatus: Equatable, Sendable {
    public var limit = 0
    public var remaining = -1
    public var reset: Date?
    public init(limit: Int = 0, remaining: Int = -1, reset: Date? = nil) { self.limit = limit; self.remaining = remaining; self.reset = reset }
}

/// Reads projects and their releases from GitHub, GitLab and Forgejo/Gitea sites (Codeberg) through one interface.
///
/// - The GitHub token goes only to api.github.com, never to any other site.
/// - Every request can be conditional (`If-None-Match`): when nothing changed the answer is "304 not modified", which costs nothing against
///   GitHub's hourly allowance. That is how a check of a whole library stays cheap.
public actor SourceClient {
    private var token: String?
    private let send: HTTPSend
    public private(set) var rate = RateStatus()

    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private var searchTokens = -1.0
    private var searchStamp = Date.distantPast
    private var recent: [String: Recent] = [:]
    private var reuse = Set<String>()
    private var users: [String: UserInfo] = [:]

    public init(token: String? = nil, send: @escaping HTTPSend = HTTP.live,
                now: @escaping @Sendable () -> Date = { Date() }, sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.token = (token?.isEmpty ?? true) ? nil : token
        self.send = send
        self.now = now
        self.sleep = sleep
    }

    public func setToken(_ token: String?) { self.token = (token?.isEmpty ?? true) ? nil : token }
    public var hasToken: Bool { token != nil }

    // MARK: where a source lives

    enum Kind { case github, gitlab, forgejo }

    static func split(_ source: String) -> (kind: Kind, host: String) {
        switch source {
        case "github": return (.github, "github.com")
        case "gitlab": return (.gitlab, "gitlab.com")
        case "codeberg": return (.forgejo, "codeberg.org")
        default:
            if source.hasPrefix("forgejo:") { return (.forgejo, String(source.dropFirst(8))) }
            if source.hasPrefix("gitlab:") { return (.gitlab, String(source.dropFirst(7))) }
            return (.github, "github.com")
        }
    }

    /// A site's name must look like a real public web address. The library file is data, so a name like `localhost` or `192.168.0.1` isn't followed.
    public static func isUsableHost(_ host: String) -> Bool {
        guard host.range(of: #"^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+(:[0-9]{1,5})?$"#, options: .regularExpression) != nil else { return false }
        let name = host.split(separator: ":")[0]
        return name.split(separator: ".").last.map { $0.contains { $0.isLetter } } ?? false      // not an IP address
    }

    private static func escaped(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")) ?? s
    }

    // MARK: public reads

    public func repo(source: String, owner: String, repo: String) async throws -> RepoInfo {
        let key = SyncApp.makeKey(source: source, owner: owner, repo: repo)
        if reuse.remove("repo|" + key) != nil, let info = fresh(key)?.info { return info }
        let (kind, host) = Self.split(source)
        let info: RepoInfo
        switch kind {
        case .github: info = try await githubRepo(owner, repo)
        case .gitlab: info = try await gitlabRepo(host, owner, repo)
        case .forgejo: info = try await forgejoRepo(host, owner, repo, source: source)
        }
        remember(key) { $0.info = info }
        return info
    }

    public func releases(source: String, owner: String, repo: String, etag: String?) async throws -> ReleaseResult {
        let key = SyncApp.makeKey(source: source, owner: owner, repo: repo)
        if reuse.remove("releases|" + key) != nil, let result = fresh(key)?.releases { return result }
        let (kind, host) = Self.split(source)
        let result: ReleaseResult
        switch kind {
        case .github: result = try await githubReleases(owner, repo, etag)
        case .gitlab: result = try await gitlabReleases(host, owner, repo, etag)
        case .forgejo: result = try await forgejoReleases(host, owner, repo, etag)
        }
        if !result.notModified { remember(key) { $0.releases = result } }
        return result
    }

    // MARK: what was just read (so looking at a project, then adding it, doesn't ask twice)

    private struct Recent { var at: Date; var info: RepoInfo?; var releases: ReleaseResult?; var readme: String? }
    static let recentLife: TimeInterval = 600

    private func fresh(_ key: String) -> Recent? { recent[key].flatMap { now().timeIntervalSince($0.at) < Self.recentLife ? $0 : nil } }

    private func remember(_ key: String, _ change: (inout Recent) -> Void) {
        var r = fresh(key) ?? Recent(at: now())
        change(&r)
        recent[key] = r
        if recent.count > 60, let oldest = recent.min(by: { $0.value.at < $1.value.at })?.key { recent[oldest] = nil }
    }

    /// The same as `repo`, answered from what was read in the last ten minutes when there is something.
    public func recentRepo(source: String, owner: String, repo: String) async throws -> RepoInfo {
        if let info = fresh(SyncApp.makeKey(source: source, owner: owner, repo: repo))?.info { return info }
        return try await self.repo(source: source, owner: owner, repo: repo)
    }

    /// The same as `releases`, answered from what was read in the last ten minutes when there is something.
    public func recentReleases(source: String, owner: String, repo: String) async throws -> ReleaseResult {
        if let result = fresh(SyncApp.makeKey(source: source, owner: owner, repo: repo))?.releases { return result }
        return try await releases(source: source, owner: owner, repo: repo, etag: nil)
    }

    /// The next look at this project uses what was read a moment ago: it is being added, and its details are already here.
    public func reuseOnce(_ info: RepoInfo) {
        let key = SyncApp.makeKey(source: info.source, owner: info.ownerLogin, repo: info.name)
        remember(key) { $0.info = info }
        reuse.insert("repo|" + key)
        if fresh(key)?.releases != nil { reuse.insert("releases|" + key) }
    }

    /// Finds out what kind of site an `unknown:host` address is, by asking it for the project: Forgejo/Gitea first, then GitLab. No token is ever
    /// sent. Other addresses come back unchanged. The project's page is remembered, so `recentRepo` afterwards costs nothing.
    public func resolve(_ ref: RepoRef) async throws -> RepoRef {
        guard ref.source.hasPrefix("unknown:") else { return ref }
        let host = String(ref.source.dropFirst("unknown:".count))
        try usable(host)
        let forgejo = RepoRef(source: "forgejo:" + host, owner: ref.owner, repo: ref.repo)
        do { _ = try await recentRepo(source: forgejo.source, owner: forgejo.owner, repo: forgejo.repo); return forgejo }
        catch let e as SourceError where e.status == 0 {          // no answer at all, so there is no point in asking again
            throw SourceError(e.message.contains("too long") ? "\(host) took too long to respond." : "Can't reach \(host). Check the address and your internet connection.")
        } catch is SourceError {}
        let path = ref.fullPath ?? "\(ref.owner)/\(ref.repo)", parts = path.split(separator: "/").map(String.init)
        let gitlab = RepoRef(source: "gitlab:" + host, owner: parts.dropLast().joined(separator: "/"), repo: parts.last ?? ref.repo, fullPath: path)
        do { _ = try await recentRepo(source: gitlab.source, owner: gitlab.owner, repo: gitlab.repo); return gitlab }
        catch is SourceError {}
        throw SourceError("ReleaseSync couldn't find a project at that address. It can read GitHub, GitLab, Codeberg and self-hosted Forgejo/Gitea or GitLab sites.")
    }

    /// The project's source code as if it were a release: the newest commit on its main branch, with the code as one .zip to download. Its version
    /// reads like main@5397c0a, and its date is the commit's, so a newer commit shows as an update. The same as `GetSourceAsync` in ReleaseSync.Core.
    public func sourceCode(source: String, owner: String, repo: String) async throws -> ReleaseResult {
        let (kind, host) = Self.split(source)
        let info = try await self.repo(source: source, owner: owner, repo: repo)
        let branch = info.defaultBranch ?? "main", what = "\(owner)/\(repo)"
        func text(_ v: JSONValue?, _ name: String) -> String { ((try? v?.string(name)) ?? nil) ?? "" }
        let sha: String, message: String, date: Timestamp?, archive: String
        switch kind {
        case .github:
            let c = try json(try await githubGet("repos/\(Self.escaped(owner))/\(Self.escaped(repo))/commits/\(Self.escaped(branch))", what: what))
            let commit = c.present("commit")
            sha = text(c, "sha"); message = text(commit, "message"); date = (try? commit?.present("committer")?.timestamp("date")) ?? nil
            archive = "https://github.com/\(owner)/\(repo)/archive/\(sha).zip"
        case .gitlab:
            let c = try json(try await otherGet("https://\(host)/api/v4/projects/\(Self.escaped(owner + "/" + repo))/repository/commits/\(Self.escaped(branch))", what: what))
            sha = text(c, "id"); message = text(c, "message"); date = (try? c.timestamp("committed_date")) ?? nil
            archive = "https://\(host)/\(owner)/\(repo)/-/archive/\(sha)/\(repo)-\(sha).zip"
        case .forgejo:
            let reply = try await otherGet("https://\(host)/api/v1/repos/\(Self.escaped(owner))/\(Self.escaped(repo))/commits?sha=\(Self.escaped(branch))&limit=1&stat=false", what: what, forgejo: true, host: host)
            guard case .array(let items) = try json(reply), let c = items.first else { throw SourceError("\(what) has no source code yet.") }
            let commit = c.present("commit")
            sha = text(c, "sha"); message = text(commit, "message"); date = (try? commit?.present("committer")?.timestamp("date")) ?? nil
            archive = "https://\(host)/\(owner)/\(repo)/archive/\(sha).zip"
        }
        guard sha.count >= 7, sha.allSatisfy(\.isHexDigit) else { throw SourceError("\(what) has no source code yet.") }
        let short = String(sha.prefix(7))
        var rel = ReleaseInfo()
        rel.tag = "\(branch)@\(short)"; rel.name = "Source code, \(branch) branch"; rel.body = message; rel.publishedAt = date
        rel.htmlUrl = RepoRef.urlFor(source: source, owner: owner, repo: repo) + (kind == .gitlab ? "/-/commit/" : "/commit/") + sha
        rel.assets = [AssetInfo(name: "\(repo)-\(branch.replacingOccurrences(of: "/", with: "-"))-\(short).zip", url: archive)]
        return ReleaseResult(releases: [rel])
    }

    /// GitHub's build records for a file with this fingerprint, as GitHub sends them (nil: none, which is normal). Read with `Provenance.parse`.
    public func attestations(owner: String, repo: String, sha256: String) async -> String? {
        guard sha256.count == 64, sha256.allSatisfy(\.isHexDigit) else { return nil }
        guard let reply = try? await githubGet("repos/\(Self.escaped(owner))/\(Self.escaped(repo))/attestations/sha256:\(sha256.lowercased())", what: "\(owner)/\(repo)") else { return nil }
        return String(decoding: reply.body, as: UTF8.self)
    }

    // MARK: searching

    // GitHub allows about 30 searches a minute with a token and 10 without. A small bucket lets a whole tab (a handful of searches) go out at
    // once, then paces the rest so nothing is refused. (The same numbers as the Windows app.)
    private var searchCapacity: Double { token != nil ? 16 : 6 }
    private var searchRefillPerSecond: Double { token != nil ? 0.45 : 0.15 }

    private func refillSearch() {
        let t = now()
        if searchTokens < 0 { searchTokens = searchCapacity; searchStamp = t; return }
        searchTokens = min(searchCapacity, searchTokens + max(0, t.timeIntervalSince(searchStamp)) * searchRefillPerSecond)
        searchStamp = t
    }

    /// How many searches could go out right now without waiting. Background work uses this to stay out of the way.
    public var searchesAvailable: Double { refillSearch(); return searchTokens }

    private func takeSearch() async throws {
        while true {
            refillSearch()
            if searchTokens >= 1 { searchTokens -= 1; return }
            try await sleep(max(0.05, min((1 - searchTokens) / searchRefillPerSecond, 5)))      // never a busy loop
        }
    }

    /// A plain list of repositories for a GitHub search, ordered by `sort` (stars, updated…), most first.
    public func search(_ query: String, sort: String, perPage: Int) async throws -> [RepoInfo] {
        try await takeSearch()
        let reply = try await githubGet("search/repositories?q=\(Self.escaped(query))&per_page=\(perPage)&sort=\(sort)&order=desc", what: "That search")
        guard case .array(let items)? = try json(reply).member("items") else { return [] }
        return items.map(RepoInfo.init(github:))
    }

    /// One page of a search the person typed, and how many projects match in all. No `sort` means GitHub's own best match.
    public func searchPage(_ query: String, sort: String? = nil, page: Int, perPage: Int = 24) async throws -> (items: [RepoInfo], total: Int) {
        try await takeSearch()
        let order = sort.map { "&sort=\(Self.escaped($0))&order=desc" } ?? ""
        let v = try json(try await githubGet("search/repositories?q=\(Self.escaped(query))&per_page=\(perPage)&page=\(page)\(order)", what: "That search"))
        guard case .array(let items)? = try v.member("items") else { return ([], 0) }
        return (items.map(RepoInfo.init(github:)), (try? v.int("total_count")) ?? items.count)
    }

    // MARK: people

    /// A person's or organization's public profile. Asked for once per run.
    public func user(_ login: String) async throws -> UserInfo {
        if let hit = users[login.lowercased()] { return hit }
        let u = UserInfo(github: try json(try await githubGet("users/\(Self.escaped(login))", what: login)))
        users[login.lowercased()] = u
        return u
    }

    /// Someone's public projects, the most recently worked on first, 30 at a time.
    public func ownerRepos(_ login: String, page: Int) async throws -> [RepoInfo] {
        guard case .array(let items) = try json(try await githubGet("users/\(Self.escaped(login))/repos?per_page=30&sort=pushed&page=\(page)", what: login)) else { return [] }
        return items.map(RepoInfo.init(github:))
    }

    /// What someone has starred, newest first, 100 at a time. Stars are public, so this works without a token.
    public func starred(_ login: String, page: Int) async throws -> [StarredRepo] {
        let reply = try await githubGet("users/\(Self.escaped(login))/starred?per_page=100&page=\(page)", what: login, accept: "application/vnd.github.star+json")
        guard case .array(let items) = try json(reply) else { return [] }
        return items.compactMap { v in v.present("repo").map { StarredRepo(repo: RepoInfo(github: $0), at: (try? v.timestamp("starred_at")) ?? nil) } }
    }

    /// The project's README as it was written, or nil when it has none. GitHub only.
    public func readme(owner: String, repo: String) async throws -> String? {
        let key = SyncApp.makeKey(source: "github", owner: owner, repo: repo)
        if let text = fresh(key)?.readme { return text.isEmpty ? nil : text }
        var text = ""
        do { text = String(decoding: try await githubGet("repos/\(Self.escaped(owner))/\(Self.escaped(repo))/readme", what: "README", accept: "application/vnd.github.raw+json").body.prefix(40_000), as: UTF8.self) }
        catch let e as SourceError where e.status == 404 {}
        remember(key) { $0.readme = text }
        return text.isEmpty ? nil : text
    }

    // MARK: requests

    private func get(_ url: String, accept: String, etag: String?, authorized: Bool) async throws -> HTTPReply {
        guard let u = URL(string: url), u.scheme == "https" else { throw SourceError("That address isn't usable.") }
        var r = URLRequest(url: u)
        r.timeoutInterval = 30
        r.setValue("ReleaseSync/1.0", forHTTPHeaderField: "User-Agent")
        r.setValue(accept, forHTTPHeaderField: "Accept")
        if authorized {
            r.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
            if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        }
        if let etag, !etag.isEmpty { r.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        do { return try await send(r) }
        catch let e as URLError where e.code == .timedOut { throw SourceError(authorized ? "GitHub took too long to respond." : "The server took too long to respond.") }
        catch is CancellationError { throw CancellationError() }
        catch { throw SourceError(authorized ? "Can't reach GitHub. Check your internet connection." : "Can't reach the server. Check your internet connection.") }
    }

    private func json(_ reply: HTTPReply) throws -> JSONValue {
        guard let text = String(data: reply.body, encoding: .utf8), let v = try? JSONParser.parse(text) else { throw SourceError("The site sent back something unexpected.", status: reply.status) }
        return v
    }

    // MARK: GitHub

    private func updateRate(_ r: HTTPReply) {
        // searches have their own, smaller allowance; the number shown is the main one
        if let res = r.headers["x-ratelimit-resource"], res.lowercased() != "core" { return }
        if let l = r.headers["x-ratelimit-limit"].flatMap(Int.init) { rate.limit = l }
        if let rem = r.headers["x-ratelimit-remaining"].flatMap(Int.init) { rate.remaining = rem }
        if let ts = r.headers["x-ratelimit-reset"].flatMap(TimeInterval.init) { rate.reset = Date(timeIntervalSince1970: ts) }
    }

    private func githubFailure(_ r: HTTPReply, _ what: String) -> SourceError {
        switch r.status {
        case 404: return SourceError("\(what) wasn't found. If it's private, add a token with access in Settings.", status: 404)
        case 401: return SourceError("GitHub rejected your access token. Check it in Settings.", status: 401)
        case 403, 429:
            if rate.remaining == 0 || r.headers["retry-after"] != nil {
                let when = rate.reset.map { $0.formatted(date: .omitted, time: .shortened) } ?? "soon"
                let tip = token == nil ? " Add a token in Settings to raise the limit to 5,000 per hour." : ""
                return SourceError("GitHub rate limit reached. It resets at \(when).\(tip)", status: r.status, rateLimited: true)
            }
            return SourceError("GitHub denied the request (403).", status: r.status)
        default: return SourceError("GitHub returned an error (\(r.status)).", status: r.status)
        }
    }

    private func githubGet(_ path: String, what: String, etag: String? = nil, accept: String = "application/vnd.github+json") async throws -> HTTPReply {
        let reply = try await get("https://api.github.com/" + path, accept: accept, etag: etag, authorized: true)
        updateRate(reply)
        if reply.status == 304 || (200..<300).contains(reply.status) { return reply }
        throw githubFailure(reply, what)
    }

    private func githubRepo(_ owner: String, _ repo: String) async throws -> RepoInfo {
        let reply = try await githubGet("repos/\(Self.escaped(owner))/\(Self.escaped(repo))", what: "\(owner)/\(repo)")
        return RepoInfo(github: try json(reply))
    }

    private func githubReleases(_ owner: String, _ repo: String, _ etag: String?) async throws -> ReleaseResult {
        let reply = try await githubGet("repos/\(Self.escaped(owner))/\(Self.escaped(repo))/releases?per_page=20", what: "\(owner)/\(repo)", etag: etag)
        if reply.status == 304 { return ReleaseResult(notModified: true, etag: etag) }
        guard case .array(let items) = try json(reply) else { throw SourceError("The site sent back something unexpected.", status: reply.status) }
        return ReleaseResult(etag: reply.headers["etag"], releases: ReleaseInfo.sortedNewestFirst(items.map(ReleaseInfo.init(github:)).filter { !$0.draft }))
    }

    // MARK: other sites (no token is ever sent)

    private func otherGet(_ url: String, what: String, etag: String? = nil, forgejo: Bool = false, host: String = "") async throws -> HTTPReply {
        let reply = try await get(url, accept: "application/json", etag: etag, authorized: false)
        switch reply.status {
        case 304, 200..<300: return reply
        case 404: throw SourceError("\(what) wasn't found.", status: 404)
        case 429: throw SourceError("Rate limit reached for that site. Try again in a minute.", status: 429, rateLimited: true)
        default: throw SourceError(forgejo ? "\(host) returned an error (\(reply.status))." : "\(what): the server returned an error (\(reply.status)).", status: reply.status)
        }
    }

    private func usable(_ host: String) throws {
        guard Self.isUsableHost(host) else { throw SourceError("That site's address isn't usable.") }
    }

    private func gitlabRepo(_ host: String, _ owner: String, _ repo: String) async throws -> RepoInfo {
        try usable(host)
        let reply = try await otherGet("https://\(host)/api/v4/projects/\(Self.escaped(owner + "/" + repo))?license=true", what: "\(owner)/\(repo)")
        let e = try json(reply)
        let path = (try? e.string("path_with_namespace")) ?? "\(owner)/\(repo)"
        var info = RepoInfo()
        info.fullName = path
        info.name = (try? e.string("path")) ?? repo
        info.description = try? e.string("description")
        info.stars = (try? e.int("star_count")) ?? 0
        info.forks = (try? e.int("forks_count")) ?? 0
        info.openIssues = (try? e.int("open_issues_count")) ?? 0
        info.htmlUrl = try? e.string("web_url")
        info.archived = (try? e.bool("archived")) ?? false
        info.createdAt = try? e.timestamp("created_at")
        info.pushedAt = try? e.timestamp("last_activity_at")
        info.defaultBranch = try? e.string("default_branch")
        info.ownerLogin = path.contains("/") ? String(path[..<path.lastIndex(of: "/")!]) : owner
        info.avatarUrl = ((try? e.string("avatar_url")) ?? nil) ?? ((try? e.present("namespace")?.string("avatar_url")) ?? nil)
        info.topics = ((try? e.stringList("topics")) ?? []).filter { !$0.isEmpty }
        if let lic = e.present("license") { info.licenseName = ((try? lic.string("nickname")) ?? nil) ?? (try? lic.string("name")) ?? nil }
        info.source = host == "gitlab.com" ? "gitlab" : "gitlab:" + host
        return info
    }

    private func gitlabReleases(_ host: String, _ owner: String, _ repo: String, _ etag: String?) async throws -> ReleaseResult {
        try usable(host)
        let reply = try await otherGet("https://\(host)/api/v4/projects/\(Self.escaped(owner + "/" + repo))/releases?per_page=20", what: "\(owner)/\(repo)", etag: etag)
        if reply.status == 304 { return ReleaseResult(notModified: true, etag: etag) }
        guard case .array(let items) = try json(reply) else { throw SourceError("The site sent back something unexpected.", status: reply.status) }
        var list: [ReleaseInfo] = []
        for e in items {
            var rel = ReleaseInfo()
            rel.tag = ((try? e.string("tag_name")) ?? nil) ?? ""
            rel.name = try? e.string("name")
            rel.body = try? e.string("description")
            rel.prerelease = (try? e.bool("upcoming_release")) ?? false
            rel.publishedAt = ((try? e.timestamp("released_at")) ?? nil) ?? (try? e.timestamp("created_at")) ?? nil
            rel.htmlUrl = (try? e.present("_links")?.string("self")) ?? nil
            if let links = e.present("assets")?.present("links"), case .array(let ls) = links {
                for l in ls {
                    var a = AssetInfo()
                    a.name = ((try? l.string("name")) ?? nil) ?? ""
                    a.url = ((try? l.string("direct_asset_url")) ?? nil) ?? ((try? l.string("url")) ?? nil) ?? ""
                    if !a.url.isEmpty && !a.name.isEmpty { rel.assets.append(a) }      // GitLab also lists links to docs and other pages
                }
            }
            if !rel.tag.isEmpty { list.append(rel) }
        }
        return ReleaseResult(etag: reply.headers["etag"], releases: ReleaseInfo.sortedNewestFirst(list))
    }

    private func forgejoRepo(_ host: String, _ owner: String, _ repo: String, source: String) async throws -> RepoInfo {
        try usable(host)
        let reply = try await otherGet("https://\(host)/api/v1/repos/\(Self.escaped(owner))/\(Self.escaped(repo))", what: "\(owner)/\(repo)")
        let e = try json(reply)
        var info = RepoInfo()
        info.fullName = ((try? e.string("full_name")) ?? nil) ?? "\(owner)/\(repo)"
        info.name = ((try? e.string("name")) ?? nil) ?? repo
        info.description = try? e.string("description")
        info.stars = (try? e.int("stars_count")) ?? 0
        info.forks = (try? e.int("forks_count")) ?? 0
        info.openIssues = (try? e.int("open_issues_count")) ?? 0
        info.watchers = (try? e.int("watchers_count")) ?? 0
        info.htmlUrl = try? e.string("html_url")
        info.homepage = try? e.string("website")
        info.archived = (try? e.bool("archived")) ?? false
        info.fork = (try? e.bool("fork")) ?? false
        info.language = try? e.string("language")
        info.createdAt = try? e.timestamp("created_at")
        info.pushedAt = try? e.timestamp("updated_at")
        info.defaultBranch = try? e.string("default_branch")
        let o = e.present("owner")
        info.ownerLogin = ((try? o?.string("login")) ?? nil) ?? owner
        info.avatarUrl = ((try? o?.string("avatar_url")) ?? nil) ?? (try? e.string("avatar_url")) ?? nil
        info.source = source
        return info
    }

    private func forgejoReleases(_ host: String, _ owner: String, _ repo: String, _ etag: String?) async throws -> ReleaseResult {
        try usable(host)
        let reply = try await otherGet("https://\(host)/api/v1/repos/\(Self.escaped(owner))/\(Self.escaped(repo))/releases?limit=20", what: "\(owner)/\(repo)", etag: etag, forgejo: true, host: host)
        if reply.status == 304 { return ReleaseResult(notModified: true, etag: etag) }
        guard case .array(let items) = try json(reply) else { throw SourceError("The site sent back something unexpected.", status: reply.status) }
        return ReleaseResult(etag: reply.headers["etag"], releases: ReleaseInfo.sortedNewestFirst(items.map(ReleaseInfo.init(github:)).filter { !$0.draft }))
    }
}
