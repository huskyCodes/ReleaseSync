import Foundation
import ReleaseSyncKit

/// More words about an app that the library, its menu and the details drawer share (the rest are in `ReleaseFacts`).
extension ReleaseFacts {
    var openSymbol: String { app.trackSource ? "folder" : "play" }
    var followText: String { app.trackSource ? "Follow releases instead of source code" : "Follow source code instead of releases" }

    var unrecognizedWords: String {
        "Your installed version, \(installed ?? ""), isn't one of this app's recent releases. If it updates itself, it may already be up to date. If so, choose Mark as installed."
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
