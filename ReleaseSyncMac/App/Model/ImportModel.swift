import Foundation
import Observation
import ReleaseSyncKit

/// What the Import page is working on: the links being imported, what was found in them, and the steps after they are in the library. (The adding
/// itself is `AddModel.importList`.) It lives as long as the app, so leaving the page loses nothing.
@MainActor
@Observable
final class ImportModel {
    /// What the text holds, shown before anything is imported.
    struct Found: Equatable {
        var fresh: [Importer.Entry] = []
        var already = 0
        var skipped = 0
    }

    var text = ""
    /// The group for the imported apps; empty keeps the groups they came with.
    var group = ""
    var matchInstalled = true
    var installAfter = false
    private(set) var found: Found?
    private(set) var status = ""
    /// What is going on after the import itself.
    private(set) var step: String?

    private let library: LibraryModel, install: InstallModel, add: AddModel, scan: ScanModel, toasts: Toasts, log: ActivityLog

    init(library: LibraryModel, install: InstallModel, add: AddModel, scan: ScanModel, toasts: Toasts, log: ActivityLog) {
        self.library = library; self.install = install; self.add = add; self.scan = scan; self.toasts = toasts; self.log = log
    }

    var isWorking: Bool { add.isImporting || step != nil }

    /// Reads the text again (off the main thread: it can be a big file).
    func look() async {
        let text = self.text
        guard !isBlankText(text) else { found = nil; return }
        let parsed = await Task.detached { Importer.parse(text) }.value
        guard text == self.text else { return }
        let known = Set(library.apps.map(\.key)), fresh = parsed.entries.filter { !known.contains($0.key) }
        found = Found(fresh: fresh, already: parsed.entries.count - fresh.count, skipped: parsed.skipped)
        if !isWorking { status = "" }
    }

    func load(_ file: URL) async {
        let content = await Task.detached { () -> String? in
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true, (values.fileSize ?? 0) < 5_000_000 else { return nil }
            var used = String.Encoding.utf8
            return (try? String(contentsOf: file, encoding: .utf8)) ?? (try? String(contentsOf: file, usedEncoding: &used))
        }.value
        guard let content else { toasts.show("That file couldn't be read.", .error); return }
        text = content
        await look()
    }

    func run() async {
        guard !isWorking else { return }
        await look()
        let keys = Set((found?.fresh ?? []).map(\.key))
        await add.importList(text, group: group, installAfter: false)
        status = add.importStatus
        let added = library.apps.filter { keys.contains($0.key) }
        guard !added.isEmpty else { return }
        text = ""; found = nil
        defer { step = nil }

        // a copy that is here already is tracked, never installed a second time
        if matchInstalled || installAfter {
            step = "Looking for the ones already on this Mac…"
            let here = await scan.copies(of: Set(added.map(\.key)))
            for app in added where install.records[app.key] == nil { if let copy = here[app.key] { await install.adopt(copy, as: app, info: library.releases[app.key], quiet: true) } }
            if !here.isEmpty { status += "  ·  \(here.count) already on this Mac" }
        }
        guard installAfter else { return }
        let todo = added.filter { install.facts($0, library.releases[$0.key]).actionText == "Install" }
        for (i, app) in todo.enumerated() {
            step = "Installing \(app.title)…  \(i + 1)/\(todo.count)"
            await install.install(app, info: library.releases[app.key])
        }
        let done = todo.filter { install.records[$0.key] != nil }.count, without = added.filter { install.records[$0.key] == nil }.count
        status += "  ·  \(done) installed" + (without > 0 ? ", \(without) not installed (see Activity)" : "")
        for app in added where install.records[app.key] == nil && !todo.contains(where: { $0.key == app.key }) { log.add("\(app.title) wasn't installed: it has no download for the Mac, or its releases couldn't be read", .warn) }
    }
}
