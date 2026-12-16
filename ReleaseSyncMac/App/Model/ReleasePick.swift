import Foundation
import ReleaseSyncKit

/// The version and the file chosen in the release list of an app's details (the Windows `ReleasePickerVM`): which versions there are, which
/// files of one could be used on this Mac, and what the button should say.
struct ReleasePick {
    let facts: ReleaseFacts
    /// What the person chose; nil is the latest version, and the best file for this Mac.
    var tag: String?
    var fileName: String?

    var app: SyncApp { facts.app }

    var releases: [ReleaseSummary] {
        if let list = facts.info?.releases, !list.isEmpty { return list }
        guard let info = facts.info, info.hasRelease else { return [] }
        var only = ReleaseSummary()
        only.tag = facts.latestTag; only.name = info.latestName; only.notes = info.latestNotes; only.published = info.latestPublished
        only.prerelease = info.latestPrerelease; only.url = info.releaseUrl; only.assets = info.assets
        return [only]
    }

    var selected: ReleaseSummary? { releases.first { $0.tag == tag } ?? releases.first { $0.tag == facts.latestTag } ?? releases.first }

    /// The files of the chosen version that could be used on this Mac, best first. (Source code is always one file that isn't made for any system.)
    var files: [AssetInfo] { app.trackSource ? selected?.assets ?? [] : MacAssets.choices(selected?.assets) }
    /// The file the person picked; nil means "the best match".
    var pickedFile: AssetInfo? { files.first { $0.name == fileName } }
    /// The file that would be used.
    var file: AssetInfo? { pickedFile ?? (app.trackSource ? files.first : MacAssets.pick(selected?.assets, pattern: app.assetPattern)) }

    func label(_ r: ReleaseSummary) -> String {
        r.tag + (r.prerelease ? "   pre-release" : "") + (r.tag == facts.latestTag ? "   latest" : "") + (r.published.map { "   ·   " + $0.friendlyAgo } ?? "")
    }
    static func label(_ a: AssetInfo) -> String { a.name + (a.size > 0 ? "   ·   " + Fmt.size(a.size) : "") }

    var installText: String {
        guard let r = selected, let have = facts.installed, !have.isEmpty else { return app.trackSource ? "Download this source" : "Install this version" }
        if r.tag == have { return app.trackSource ? "Download source again" : "Reinstall this version" }
        if facts.isNewer(have, than: r.tag) { return "Roll back to this version" }
        return app.trackSource ? "Download this source" : "Install this version"
    }

    var fileText: String { file.map(Self.label) ?? "No Mac file found in this release. You can still open its page." }
    var notesText: String { ReleaseFacts.plainNotes(selected?.notes) }
    var page: URL? { selected?.url.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil } }
}
