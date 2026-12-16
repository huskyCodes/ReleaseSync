import Foundation
import ReleaseSyncKit

/// Words about an app that the library, its menu and the details drawer share (the Windows app's `TrackedApp` has the same ones). An app that
/// follows its source code has nothing to open or install, so every label says it is source code.
extension ReleaseFacts {
    var openText: String { app.trackSource ? "Open folder" : "Open" }
    var openSymbol: String { app.trackSource ? "folder" : "play" }
    var againText: String { app.trackSource ? "Download source again" : "Reinstall" }
    var latestWord: String { app.trackSource ? "Latest commit" : "Latest release" }
    var releasedWord: String { app.trackSource ? "Committed" : "Released" }
    var pageText: String { app.trackSource ? "View this commit" : "Full release page" }
    var publishedWords: String? { info?.latestPublished.map { "\(releasedWord) \($0.friendlyAgo)" } }
    var followText: String { app.trackSource ? "Follow releases instead of source code" : "Follow source code instead of releases" }

    /// A project with no releases at all, which could still be followed through its source code.
    var couldFollowSource: Bool { !app.trackSource && !hasRelease && (error ?? "").hasPrefix("No releases") }

    /// What following source code means, said plainly.
    func sourceWords(folder: URL?) -> String {
        let branch = latestTag.split(separator: "@").first.map(String.init) ?? "main"
        return "This follows the project's source code on its \(branch) branch, not a release. Each update downloads the code exactly as published into "
            + (folder.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "its own folder")
            + ". There's no app to open and nothing is built for you, so Open folder shows the files. Your own files in that folder are kept."
    }

    var unrecognizedWords: String {
        "Your installed version, \(installed ?? ""), isn't one of this app's recent releases. If it updates itself, it may already be up to date. If so, choose Mark as installed."
    }

    /// The releases between the installed version and the latest one, newest first.
    private var missedReleases: [ReleaseSummary] {
        guard hasUpdate, let installed else { return [] }
        return (info?.releases ?? []).filter { (app.includePrereleases || app.trackSource || !$0.prerelease) && !VersionUtil.isOneOff($0.tag) && isNewer($0.tag, than: installed) }
    }

    var notesTitle: String { missedReleases.count > 1 ? "WHAT'S NEW SINCE YOUR VERSION" : "WHAT'S NEW" }

    /// When behind by several versions, the notes of every release in between, newest first.
    var notesBody: String {
        let missed = missedReleases.prefix(12)
        guard missed.count > 1 else { return Self.plainNotes(info?.latestNotes) }
        return missed.map { r in r.tag + (r.published.map { "  ·  " + $0.friendlyAgo } ?? "") + "\n" + Self.plainNotes(r.notes, max: 1500) }.joined(separator: "\n\n────────\n\n")
    }

    var notesPreview: String {
        let text = Fmt.stripMarkdown(info?.latestNotes)
        return text.count > 220 ? text.prefix(220).trimmingCharacters(in: .whitespacesAndNewlines) + "…" : text
    }

    static func plainNotes(_ markdown: String?, max: Int = 2500) -> String {
        let text = Fmt.stripMarkdown(markdown, max: max)
        return text.isEmpty ? "No release notes were provided." : text
    }
}
