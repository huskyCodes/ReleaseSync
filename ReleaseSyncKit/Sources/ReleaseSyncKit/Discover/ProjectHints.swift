import Foundation

/// One plain fact about a project that helps a person decide whether to trust it (the Windows "At a glance" list).
public struct ProjectHint: Equatable, Sendable, Identifiable {
    public enum Level: Int, Sendable { case warn, info, good }
    public var level: Level
    public var text: String
    public var id: String { text }
    public init(_ level: Level, _ text: String) { self.level = level; self.text = text }

    private static func span(_ days: Double) -> String {
        if days < 60 { return "\(Int(days)) day\(Int(days) == 1 ? "" : "s")" }
        if days < 700 { return "\(Int(days / 30)) months" }
        return "\(Fmt.oneDecimal(days / 365)) years"
    }

    /// The facts, warnings first, six at most. `owner` is the publisher's GitHub profile when it could be read.
    public static func about(_ info: RepoInfo, latest: ReleaseInfo?, owner: UserInfo?, now: Timestamp = .now()) -> [ProjectHint] {
        func days(_ t: Timestamp) -> Double { Double(now.ticks - t.ticks) / Double(Timestamp.ticksPerSecond) / 86_400 }
        var hints: [ProjectHint] = []
        if let created = info.createdAt {
            let age = days(created)
            if age < 30 { hints.append(.init(.warn, "This repository is only \(span(max(0, age))) old.")) }
            else if age >= 730 { hints.append(.init(.good, "Active for \(span(age)).")) }
        }
        if info.archived { hints.append(.init(.warn, "It's archived: no longer maintained.")) }
        else if let pushed = info.pushedAt, days(pushed) > 730 { hints.append(.init(.warn, "Not updated since \(pushed.monthAndYear).")) }
        if info.stars < 5 && info.source == "github" { hints.append(.init(.warn, "Very few people have starred it (\(info.stars)).")) }
        else if info.stars >= 1000 { hints.append(.init(.good, "Widely used (\(Fmt.count(info.stars)) stars).")) }
        // Forgejo sites don't say anything about licenses, so a missing one means nothing there
        if isBlank(info.licenseName) && isBlank(info.licenseSpdx) && SourceClient.split(info.source).kind != .forgejo { hints.append(.init(.warn, "No license is stated.")) }
        if info.fork { hints.append(.init(.info, "This is a fork of another project.")) }
        if let latest, latest.assets.contains(where: { !isBlank($0.digest) }) { hints.append(.init(.good, "Its downloads come with checksums ReleaseSync can verify.")) }
        if let owner {
            if let created = owner.createdAt, days(created) < 60 { hints.append(.init(.warn, "The publisher's GitHub account is only \(span(max(0, days(created)))) old.")) }
            else if owner.isOrganization { hints.append(.init(.good, "Published by an organization (\(owner.displayName)).")) }
        }
        return Array(hints.enumerated().sorted { ($0.element.level.rawValue, $0.offset) < ($1.element.level.rawValue, $1.offset) }.map(\.element).prefix(6))
    }
}

extension Timestamp {
    /// For example "Mar 2024".
    public var monthAndYear: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "MMM yyyy"
        return f.string(from: date)
    }
}
