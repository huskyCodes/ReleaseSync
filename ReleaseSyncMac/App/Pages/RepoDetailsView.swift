import ReleaseSyncKit
import SwiftUI

extension View {
    /// The project details and Add windows. They are one sheet that changes what it shows, so going from one to the other never drops it.
    func projectSheets() -> some View { modifier(ProjectSheets()) }
}

private struct ProjectSheets: ViewModifier {
    @Environment(AddModel.self) private var add
    @Environment(RepoDetailsModel.self) private var details
    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { add.isOpen || details.isOpen }, set: { if !$0 { add.close(); details.close() } })) {
            if add.isOpen { AddSheet() } else { RepoDetailsView() }
        }
    }
}

/// The frame both windows share: a title row with a close button, what scrolls, and a row of buttons that stays in view.
struct ProjectWindow<Title: View, Content: View, Footer: View>: View {
    let width: CGFloat
    /// How tall the scrolling part may get. A window is only as tall as what is in it.
    var maxHeight: CGFloat = 520
    let close: () -> Void
    @ViewBuilder let title: () -> Title
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer
    @State private var height: CGFloat = 120

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                title()
                Spacer(minLength: 8)
                IconButton(symbol: "xmark", help: "Close", size: 30, action: close)
            }
            .padding(.leading, 26).padding(.trailing, 18).padding(.top, 20).padding(.bottom, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 16, content: content)
                    .padding(.horizontal, 26).padding(.bottom, 20).frame(maxWidth: .infinity, alignment: .leading)
                    .background(GeometryReader { g in Color.clear.preference(key: HeightKey.self, value: g.size.height) })
            }
            .frame(height: min(height, maxHeight))
            .onPreferenceChange(HeightKey.self) { height = $0 }
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack(spacing: 10, content: footer).padding(.horizontal, 26).padding(.vertical, 16)
        }
        .frame(width: width).background(Theme.surface)
    }
}

private struct HeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// A small heading over a part of a window, as in the drawer.
struct PartHeading: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.label).foregroundStyle(Theme.faint) }
}

/// Facts that help decide whether to trust a project.
struct HintsList: View {
    let hints: [ProjectHint]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PartHeading("AT A GLANCE")
            ForEach(hints) { h in
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Image(systemName: h.level == .warn ? "exclamationmark.triangle.fill" : h.level == .good ? "checkmark.circle.fill" : "info.circle.fill").font(.system(size: 11.5))
                        .foregroundStyle(h.level == .warn ? Theme.warn : h.level == .good ? Theme.success : Theme.faint).frame(width: 14)
                    Text(h.text).font(.system(size: 12.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// What went wrong, with a way on: Try again, or how to get more requests.
struct LookupProblem: View {
    let text: String
    let limit: Bool
    let retry: () -> Void
    @Environment(DiscoverModel.self) private var discover
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: limit ? "hourglass" : "exclamationmark.triangle.fill").foregroundStyle(Theme.warn).padding(.top, 1)
                Text(text).font(.system(size: 13)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                if limit && !discover.hasToken { TokenButtons() }
                Button("Try again", action: retry).buttonStyle(OutlineButtonStyle())
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).background(Theme.warnSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .task { await discover.refreshToken() }
    }
}

/// Everything about one project before deciding: numbers, facts, releases with the file that fits this Mac, and the README.
struct RepoDetailsView: View {
    @Environment(RepoDetailsModel.self) private var details
    @Environment(AddModel.self) private var add
    @Environment(DiscoverModel.self) private var discover
    @Environment(LibraryModel.self) private var model
    @Environment(Navigator.self) private var nav

    var body: some View {
        ProjectWindow(width: 660, close: { details.close() }) { title } content: {
            switch details.stage {
            case .closed: EmptyView()
            case .loading(let text): HStack(spacing: 12) { ProgressView().controlSize(.small); Text(text).font(.dim).foregroundStyle(Theme.dim) }.padding(.vertical, 30)
            case .failed(let text): LookupProblem(text: text, limit: details.limitReached) { Task { await details.retry() } }
            case .shown(let d): shown(d)
            }
        } footer: { footer }
    }

    private var shownDetails: RepoDetailsModel.Details? { if case .shown(let d) = details.stage { return d }; return nil }

    @ViewBuilder private var title: some View {
        if let info = shownDetails?.info {
            Avatar(name: info.name, size: 52, url: model.isDemo ? nil : info.avatarUrl.flatMap(URL.init(string:)))
            VStack(alignment: .leading, spacing: 3) {
                Text(info.name).font(.h2).foregroundStyle(Theme.text).lineLimit(1)
                Text(info.source == "github" ? info.fullName : "\(info.fullName) · \(RepoLinks.sourceName(info.source))").font(.faint).foregroundStyle(Theme.faint).lineLimit(1).textSelection(.enabled)
            }
        } else { Text("Project details").font(.h2).foregroundStyle(Theme.text) }
    }

    @ViewBuilder private var footer: some View {
        if let info = shownDetails?.info {
            let key = SyncApp.makeKey(source: info.source, owner: info.ownerLogin, repo: info.name), tracked = model.apps.first { $0.key == key }, saved = model.tryLater.contains { $0.key == key }
            if tracked == nil {
                Button { Task { await add.toggleTryLater(info) } } label: { Label(saved ? "On your try-later list" : "Try later", systemImage: saved ? "bookmark.fill" : "bookmark") }
                    .buttonStyle(OutlineButtonStyle()).help(saved ? "Click to take it off the list" : "Keep it on a list to look at later")
            }
            Spacer()
            Button("Close") { details.close() }.buttonStyle(OutlineButtonStyle()).keyboardShortcut(.cancelAction)
            if let tracked { Button("Open in library") { details.close(); nav.show(.library); nav.open(tracked) }.buttonStyle(PrimaryButtonStyle()) }
            else { Button(details.existing == nil ? "Add to library" : "Use this one") { Task { await add.open(repo: info, existing: details.existing) } }.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction) }
        } else {
            Spacer()
            Button("Close") { details.close() }.buttonStyle(OutlineButtonStyle()).keyboardShortcut(.cancelAction)
        }
    }

    @ViewBuilder private func shown(_ d: RepoDetailsModel.Details) -> some View {
        let info = d.info
        if !isBlankText(info.description) { Text(info.description!).font(.system(size: 13.5)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
        HStack(spacing: 10) {
            stat("STARS", info.stars.compact); stat("FORKS", info.forks.compact); stat("OPEN ISSUES", info.openIssues.compact); stat("LAST UPDATE", info.pushedAt?.friendlyAgo ?? "Unknown")
        }
        ChipFlow(spacing: 8) {
            if let l = info.language, !l.isEmpty { Pill(text: l) }
            if let license { Pill(text: license) }
            if let c = info.createdAt { Pill(text: "Created \(c.monthAndYear)") }
            if info.archived { Pill(text: "Archived", kind: .warn) }
            ForEach(info.topics.prefix(12), id: \.self) { Pill(text: $0, kind: .accent) }
        }
        ViewThatFits(in: .horizontal) { HStack(spacing: 10) { links(info) }; VStack(alignment: .leading, spacing: 8) { links(info) } }
        if !d.hints.isEmpty { HintsList(hints: d.hints) }
        releases(d)
        if info.source == "github" { readme(d) }
    }

    private var license: String? {
        guard let info = shownDetails?.info else { return nil }
        if let id = info.licenseSpdx, !id.isEmpty, id != "NOASSERTION" { return id }
        if let name = info.licenseName, !name.isEmpty { return info.licenseSpdx == "NOASSERTION" ? "Custom license" : name }
        return info.source == "github" ? "No license" : nil
    }

    private func stat(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.label).foregroundStyle(Theme.faint).lineLimit(1)
            Text(value).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 14).padding(.vertical, 11).frame(maxWidth: .infinity, alignment: .leading).background(Theme.soft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder private func links(_ info: RepoInfo) -> some View {
        if info.source == "github" { Button("More from \(info.ownerLogin)") { discover.showOwner(source: info.source, login: info.ownerLogin) }.buttonStyle(OutlineButtonStyle(height: 32)) }
        if let url = RepoLinks.url(source: info.source, owner: info.ownerLogin, repo: info.name) { Link("Open on \(RepoLinks.sourceName(info.source))", destination: url).buttonStyle(OutlineButtonStyle(height: 32)) }
        if let site = info.homepage, let url = URL(string: site), url.scheme?.lowercased() == "https", url.host != nil { Link("Website", destination: url).buttonStyle(OutlineButtonStyle(height: 32)).help(site) }
    }

    @ViewBuilder private func releases(_ d: RepoDetailsModel.Details) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            PartHeading("RELEASES")
            if let list = d.releases {
                if let latest = d.latest {
                    let choices = MacAssets.choices(latest.assets), best = MacAssets.pick(latest.assets)
                    VStack(alignment: .leading, spacing: 8) {
                        releaseLine(latest, latest: true)
                        if choices.isEmpty { Label("Nothing in this release installs on a Mac.", systemImage: "exclamationmark.triangle.fill").font(.system(size: 12.5)).foregroundStyle(Theme.warn) }
                        ForEach(choices.prefix(5), id: \.name) { a in
                            HStack(spacing: 8) {
                                Image(systemName: "shippingbox").font(.system(size: 11)).foregroundStyle(Theme.faint)
                                Text(a.name).font(.system(size: 12.5)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
                                if a == best { Pill(text: "Best for this Mac", kind: .success) }
                                Spacer(minLength: 6)
                                if a.size > 0 { Text(Fmt.size(a.size)).font(.faint).foregroundStyle(Theme.faint) }
                            }
                        }
                        let others = latest.assets.count - choices.count
                        if others > 0 && !choices.isEmpty { Text("and \(others) other file\(others == 1 ? "" : "s") for other systems").font(.faint).foregroundStyle(Theme.faint) }
                    }
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(Theme.soft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    ForEach(list.filter { $0.tag != latest.tag }.prefix(4), id: \.tag) { releaseLine($0, latest: false).padding(.horizontal, 14) }
                } else if let problem = d.problem { Text(problem).font(.dim).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true) }
                else { Text("Nothing has been released yet. You can add it and follow its source code.").font(.dim).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true) }
            } else { waiting("Looking at its releases…") }
        }
    }

    private func releaseLine(_ r: ReleaseInfo, latest: Bool) -> some View {
        HStack(spacing: 8) {
            Text(r.tag).font(.system(size: 13, weight: latest ? .semibold : .regular)).foregroundStyle(Theme.text).lineLimit(1)
            if latest { Pill(text: "Latest", kind: .accent) }
            if r.prerelease { Pill(text: "Pre-release", kind: .warn) }
            Spacer(minLength: 6)
            if let at = r.publishedAt { Text(at.friendlyAgo).font(.faint).foregroundStyle(Theme.faint) }
        }
    }

    private func readme(_ d: RepoDetailsModel.Details) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            PartHeading("README")
            if let text = d.readme {
                Text(!text.isEmpty ? text : d.problem ?? "This repository doesn't have a README.").font(.system(size: 12.5)).foregroundStyle(Theme.dim).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            } else { waiting("Reading the README…") }
        }
    }

    private func waiting(_ text: String) -> some View { HStack(spacing: 10) { ProgressView().controlSize(.small); Text(text).font(.dim).foregroundStyle(Theme.dim) } }
}
