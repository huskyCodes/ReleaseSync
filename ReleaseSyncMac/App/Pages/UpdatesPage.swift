import AppKit
import ReleaseSyncKit
import SwiftUI

struct UpdatesPage: View {
    @Environment(LibraryModel.self) private var model
    @Environment(InstallModel.self) private var install
    @Environment(Toasts.self) private var toasts
    @Environment(Navigator.self) private var nav

    private var items: [(app: SyncApp, info: AppRelease?, facts: ReleaseFacts)] {
        model.apps.filter { !$0.hidden }.map { ($0, model.releases[$0.key], install.facts($0, model.releases[$0.key])) }
    }

    var body: some View {
        let all = items
        let waiting = all.filter { $0.facts.hasUpdate }.sorted { $0.app.title.localizedCaseInsensitiveCompare($1.app.title) == .orderedAscending }
        let installed = all.filter { $0.facts.isInstalled }
        let ignored = all.filter { $0.facts.updateIgnored }
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                PageHeader(title: "Updates", subtitle: subtitle(waiting.count, installed.count))
                Spacer()
                HStack(spacing: 10) {
                    Button { Task { await checkNow(model, toasts) } } label: { Label(model.isChecking ? "Checking…" : "Check now", systemImage: "arrow.clockwise") }
                        .buttonStyle(OutlineButtonStyle()).disabled(model.isChecking || model.isBusy)
                    Button { Task { await install.updateAll(waiting.map { ($0.app, $0.info) }) } } label: { Label("Update all (\(waiting.count))", systemImage: "arrow.down.circle") }
                        .buttonStyle(PrimaryButtonStyle()).disabled(waiting.isEmpty || waiting.contains { install.progress(for: $0.app.key) != nil })
                }
            }
            .padding(.horizontal, Theme.pagePadding).padding(.top, 14).padding(.bottom, 16)
            if installed.isEmpty {
                EmptyMessage(symbol: "arrow.triangle.2.circlepath", title: "Nothing installed yet",
                             message: "Apps you install with ReleaseSync on this Mac show up here, and ReleaseSync tells you when one has a new version. Pick an app in your Library and press Install.", brand: true) {
                    Button { nav.show(.library) } label: { Label("Open your Library", systemImage: "books.vertical") }.buttonStyle(PrimaryButtonStyle(height: 40))
                }
            } else if waiting.isEmpty {
                EmptyMessage(symbol: "checkmark.circle", title: "Everything is up to date",
                             message: "\(installed.count) app\(installed.count == 1 ? "" : "s") installed here" + (ignored.isEmpty ? "." : ", and \(ignored.count) with a newer version you chose to ignore."))
            } else {
                ScrollView {
                    LazyVStack(spacing: Theme.panelGap) {
                        ForEach(waiting, id: \.app.key) { UpdateRow(app: $0.app, facts: $0.facts) }
                    }
                    .padding(.horizontal, Theme.pagePadding).padding(.bottom, 32)
                }
            }
        }
    }

    private func subtitle(_ waiting: Int, _ installed: Int) -> String {
        if installed == 0 { return "Nothing installed yet" }
        if waiting == 0 { return "All \(installed) installed app\(installed == 1 ? " is" : "s are") up to date" }
        return "\(waiting) update\(waiting == 1 ? "" : "s") available  ·  \(installed) installed"
    }
}

private struct UpdateRow: View {
    @Environment(Navigator.self) private var nav
    @Environment(LibraryModel.self) private var model
    let app: SyncApp
    let facts: ReleaseFacts

    var body: some View {
        ClickableCard(radius: Theme.rowRadius, padding: EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16), action: { nav.open(app) }) {
            HStack(spacing: 14) {
                Avatar(name: app.title, size: Theme.rowAvatar, url: facts.avatarURL(allowed: !model.isDemo))
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.title).font(.h3).foregroundStyle(Theme.text).lineLimit(1)
                    Text(facts.versionText).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.accentText).lineLimit(1)
                    if facts.versionUnrecognized { Text("This version isn't one of its recent releases.").font(.faint).foregroundStyle(Theme.faint) }
                }
                Spacer(minLength: 10)
                InstallButton(app: app, facts: facts)
            }
        }
    }
}
