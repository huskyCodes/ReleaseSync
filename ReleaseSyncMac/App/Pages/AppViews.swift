import ReleaseSyncKit
import SwiftUI

/// How far along an install is, with a way to stop it.
struct AppProgressView: View {
    @Environment(InstallModel.self) private var install
    let app: SyncApp
    let progress: InstallProgress
    var showsText = true

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                if let f = progress.fraction { ProgressView(value: min(max(f, 0), 1)) } else { ProgressView().progressViewStyle(.linear) }
                IconButton(symbol: "xmark", help: "Cancel", size: 24) { install.cancel(app) }
            }
            if showsText { Text(progress.text).font(.faint).foregroundStyle(Theme.faint).lineLimit(1) }
        }
        .tint(Theme.accent)
        .help(progress.text)
    }
}

/// Install, Update or Download source: what there is to do for an app right now. Nothing when there is nothing to do.
struct AppActionButton: View {
    @Environment(AppActions.self) private var actions
    let app: SyncApp
    let facts: ReleaseFacts
    var height: CGFloat = Theme.buttonHeight
    var symbol = true

    var body: some View {
        if let title = facts.actionText {
            Button { Task { await actions.installOrUpdate(app) } } label: {
                HStack(spacing: 8) {
                    if symbol { Image(systemName: "arrow.down.circle").font(.system(size: 13, weight: .medium)) }
                    Text(title).lineLimit(1)
                }
                .fixedSize()
            }
            .buttonStyle(PrimaryButtonStyle(height: height))
            .help(facts.macAsset.map { "Downloads \($0.name)" + ($0.size > 0 ? " (\(Fmt.size($0.size)))" : "") } ?? "")
        }
    }
}

/// What a card and a row share: a click or Return opens the details, Delete asks to stop tracking, a right click has the menu, and it can be dragged to a group.
private struct AppSurface: ViewModifier {
    @Environment(AppActions.self) private var actions
    @Environment(Navigator.self) private var nav
    @FocusState private var focused: Bool
    let app: SyncApp
    let radius: CGFloat

    func body(content: Content) -> some View {
        content
            .overlay { if focused { RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.accent, lineWidth: 2) } }
            .contextMenu { AppMenu(app: app) }
            .draggable(app.key) { Text(app.title).font(.cardTitle).foregroundStyle(Theme.text).card(radius: Theme.rowRadius, padding: EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14)) }
            .focusable().focused($focused).focusEffectDisabled()
            .onKeyPress(.return) { nav.open(app); return .handled }
            .onDeleteCommand { actions.askRemove(app, always: true) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(app.title)
            .accessibilityAction { nav.open(app) }
    }
}

/// An app in the grid.
struct AppCard: View {
    @Environment(Navigator.self) private var nav
    @Environment(LibraryModel.self) private var model
    @Environment(InstallModel.self) private var install
    @Environment(AppActions.self) private var actions
    let app: SyncApp

    var body: some View {
        let facts = actions.facts(app)
        ClickableCard(dimmed: app.hidden, action: { nav.open(app) }) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 12) {
                    Avatar(name: app.title, url: facts.avatarURL(allowed: !model.isDemo))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.title).font(.cardTitle).foregroundStyle(Theme.text).lineLimit(1)
                        Text(app.fullName).font(.faint).foregroundStyle(Theme.faint).lineLimit(1)
                    }
                    .frame(minHeight: Theme.avatar)
                    Spacer(minLength: 0)
                    HStack(spacing: 0) { StarButton(app: app); MoreButton(app: app) }.padding(.top, -4).padding(.trailing, -6)
                }
                Text(facts.blurb).font(.dim).foregroundStyle(Theme.dim).lineLimit(2)
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .topLeading).padding(.vertical, 12)
                HStack {
                    ViewThatFits(in: .horizontal) {
                        version(facts.versionText)
                        version(facts.hasUpdate ? "→ " + facts.latestTag : facts.versionText)      // long versions: the new one matters most
                    }
                    .help(facts.versionText)
                    Spacer(minLength: 10)
                    Pill(text: facts.statusText, kind: facts.statusKind, dot: true).fixedSize().help(facts.error ?? facts.noInstallableFileText ?? "")
                }
                Group {
                    if let p = install.progress(for: app.key) { AppProgressView(app: app, progress: p) } else { idle(facts) }
                }
                .frame(maxWidth: .infinity, minHeight: Theme.buttonHeight, alignment: .leading).padding(.top, 14)
            }
        }
        .modifier(AppSurface(app: app, radius: Theme.cardRadius))
    }

    private func idle(_ facts: ReleaseFacts) -> some View {
        HStack(spacing: 8) {
            AppActionButton(app: app, facts: facts)
            if facts.isInstalled && install.canOpen(app) { Button(facts.launchText) { actions.open(app) }.buttonStyle(SoftButtonStyle()).fixedSize() }
            if let error = facts.error, !facts.hasRelease {
                Text(error).font(.faint).foregroundStyle(facts.statusKind == .danger ? Theme.danger : Theme.faint).lineLimit(2).help(error)
            } else {
                ViewThatFits(in: .horizontal) {
                    Text(facts.publishedLine ?? "Added \(app.addedAt.friendlyDate)").font(.faint).foregroundStyle(Theme.faint).lineLimit(1)
                    Color.clear.frame(width: 0, height: 0)      // no room: left out rather than cut short
                }
            }
        }
    }

    private func version(_ text: String) -> some View {
        Label(text, systemImage: "shippingbox").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.text).labelStyle(.titleAndIcon).lineLimit(1)
    }
}

/// An app in the list.
struct AppRow: View {
    @Environment(Navigator.self) private var nav
    @Environment(LibraryModel.self) private var model
    @Environment(InstallModel.self) private var install
    @Environment(AppActions.self) private var actions
    let app: SyncApp

    var body: some View {
        let facts = actions.facts(app)
        ClickableCard(radius: Theme.rowRadius, padding: EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 12), dimmed: app.hidden, action: { nav.open(app) }) {
            HStack(spacing: 14) {
                Avatar(name: app.title, size: Theme.rowAvatar, url: facts.avatarURL(allowed: !model.isDemo))
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.title).font(.h3).foregroundStyle(Theme.text).lineLimit(1)
                    Text(facts.hasRelease ? facts.blurb : facts.error ?? facts.blurb).font(.faint).foregroundStyle(Theme.faint).lineLimit(1)
                }
                .frame(minWidth: 100, maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 5) {
                    Text(facts.versionText).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.8).help(facts.versionText)
                    Pill(text: facts.statusText, kind: facts.statusKind, dot: true).help(facts.error ?? facts.noInstallableFileText ?? "")
                }
                .frame(width: 170, alignment: .leading)
                HStack(spacing: 4) {
                    if let p = install.progress(for: app.key) { AppProgressView(app: app, progress: p, showsText: false).frame(width: 130) }
                    else {
                        AppActionButton(app: app, facts: facts, symbol: false)
                        if facts.isInstalled && install.canOpen(app) { IconButton(symbol: facts.openSymbol, help: facts.launchText, size: 28) { actions.open(app) } }
                    }
                    StarButton(app: app)
                    MoreButton(app: app)
                }
                .frame(minWidth: 170, alignment: .trailing)
            }
        }
        .modifier(AppSurface(app: app, radius: Theme.rowRadius))
    }
}
