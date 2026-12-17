import ReleaseSyncKit
import SwiftUI

/// Every app with a newer version, what's new in it, and buttons to update one or all (the Windows `UpdatesView`).
struct UpdatesPage: View {
    @Environment(LibraryModel.self) private var model
    @Environment(InstallModel.self) private var install
    @Environment(AppActions.self) private var actions
    @Environment(UpdateScheduler.self) private var scheduler
    @Environment(Navigator.self) private var nav

    var body: some View {
        let all = model.apps.filter { !$0.hidden }.map { actions.facts($0) }
        let waiting = all.filter(\.hasUpdate).sorted { $0.app.title.localizedCaseInsensitiveCompare($1.app.title) == .orderedAscending }
        let ignored = all.filter(\.updateIgnored).count
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                PageHeader(title: "Updates", subtitle: "\(waiting.count) available  ·  \(actions.lastCheckText)")
                if !waiting.isEmpty {
                    let todo = actions.updatable, working = waiting.contains { install.progress(for: $0.app.key) != nil }
                    Button { Task { await scheduler.updateAll() } } label: { Label(working ? "Updating…" : "Update everything", systemImage: "arrow.down.circle") }
                        .buttonStyle(PrimaryButtonStyle(height: 40)).fixedSize().disabled(working || todo.isEmpty)
                }
            }
            .padding(.horizontal, Theme.pagePadding).padding(.top, 14).padding(.bottom, 18)
            if waiting.isEmpty { caughtUp(installed: all.filter(\.isInstalled).count, ignored: ignored) } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(waiting, id: \.app.key) { UpdateCard(facts: $0) }
                        if ignored > 0 { Text(Self.ignoredText(ignored)).font(.faint).foregroundStyle(Theme.faint).padding(.top, 4) }
                    }
                    .padding(.horizontal, Theme.pagePadding).padding(.bottom, 32)
                }
            }
        }
    }

    private static func ignoredText(_ n: Int) -> String { "\(n) other app\(n == 1 ? " has" : "s have") a newer version you chose to skip or ignore." }

    private func caughtUp(installed: Int, ignored: Int) -> some View {
        VStack(spacing: 0) {
            Image(systemName: installed == 0 ? "tray" : "checkmark").font(.system(size: 34, weight: .medium)).foregroundStyle(installed == 0 ? Theme.dim : Theme.success)
                .frame(width: 84, height: 84).background(installed == 0 ? Theme.soft : Theme.successSoft, in: Circle())
            Text(installed == 0 ? "Nothing installed yet" : "You're all caught up").font(.h1).foregroundStyle(Theme.text).padding(.top, 22).padding(.bottom, 6)
            Text(installed == 0 ? "Updates for the apps you install with ReleaseSync show up here." : actions.lastCheckText).font(.system(size: 13.5)).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
            if ignored > 0 { Text(Self.ignoredText(ignored).replacingOccurrences(of: " other", with: "")).font(.dim).foregroundStyle(Theme.faint).padding(.top, 4) }
            HStack(spacing: 10) {
                if installed == 0 { Button { nav.show(.library) } label: { Label("Open your library", systemImage: "books.vertical") }.buttonStyle(PrimaryButtonStyle(height: 40)) }
                else {
                    Button { Task { await scheduler.checkNow() } } label: { Label(checkText, systemImage: "arrow.clockwise") }
                        .buttonStyle(PrimaryButtonStyle(height: 40)).disabled(model.isChecking || model.isBusy)
                }
            }
            .padding(.top, 20)
        }
        .frame(maxWidth: 440).padding(.bottom, 90).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var checkText: String {
        guard model.isChecking else { return "Check for updates" }
        return model.checkProgress.map { "Checking \($0.done)/\($0.total)" } ?? "Checking…"
    }
}

private struct UpdateCard: View {
    @Environment(Navigator.self) private var nav
    @Environment(LibraryModel.self) private var model
    @Environment(InstallModel.self) private var install
    @Environment(AppActions.self) private var actions
    let facts: ReleaseFacts

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) { what.frame(minWidth: 400); buttons }
            VStack(alignment: .trailing, spacing: 12) { what; buttons }      // a narrow window
        }
        .card()
        .contextMenu { AppMenu(app: facts.app) }
    }

    private var what: some View {
        let app = facts.app
        return HStack(alignment: .top, spacing: 16) {
            Avatar(name: app.title, size: 48, url: facts.avatarURL(allowed: !model.isDemo))
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Text(app.title).font(.system(size: 15.5, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    Pill(text: facts.versionText, kind: .accent).layoutPriority(1)
                }
                Text(about).font(.faint).foregroundStyle(Theme.faint).lineLimit(1).padding(.top, 3)
                if !facts.notesPreview.isEmpty { Text(facts.notesPreview).font(.dim).foregroundStyle(Theme.dim).lineSpacing(2).lineLimit(4).fixedSize(horizontal: false, vertical: true).padding(.top, 10) }
                if let why = facts.noInstallableFileText { Text(why).font(.faint).foregroundStyle(Theme.warn).lineLimit(3).fixedSize(horizontal: false, vertical: true).padding(.top, 6) }
                if facts.versionUnrecognized && !app.trackSource { Text("Your version isn't one of its recent releases, so it may have updated itself. Open Details to mark it as installed.").font(.faint).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true).padding(.top, 6) }
                else { Text("Open Details to read every change since your version, or to pick an older release.").font(.faint).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true).padding(.top, 6) }
                if let progress = install.progress(for: app.key) { AppProgressView(app: app, progress: progress).frame(maxWidth: 420).padding(.top, 12) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var buttons: some View {
        let app = facts.app, busy = install.progress(for: app.key) != nil
        return HStack(spacing: 8) {
            if !busy { Button("Skip") { Task { await actions.toggleSkip(app) } }.buttonStyle(SoftButtonStyle()).help("Skip this version") }
            Button("Details") { nav.open(app) }.buttonStyle(SoftButtonStyle())
            if !busy { AppActionButton(app: app, facts: facts) }
        }
        .fixedSize()
    }

    private var about: String {
        [facts.app.fullName, facts.publishedWords.map { $0.prefix(1).lowercased() + $0.dropFirst() }, facts.macAsset.flatMap { $0.size > 0 ? Fmt.size($0.size) : nil }].compactMap { $0 }.joined(separator: "  ·  ")
    }
}
