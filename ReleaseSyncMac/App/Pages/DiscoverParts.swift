import ReleaseSyncKit
import SwiftUI

// The pieces of the Discover page: tabs, the request counter, project cards, a developer's card, and the two popovers.

/// A row of choices in a soft tray, one chosen (the Windows `SegTab` look).
struct SegTabs<Value: Hashable>: View {
    let options: [(String, Value)]
    @Binding var selection: Value
    var small = false

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { i in
                let on = options[i].1 == selection
                Button { selection = options[i].1 } label: {
                    Text(options[i].0).font(.system(size: small ? 12 : 13, weight: .semibold)).foregroundStyle(on ? Theme.accentText : Theme.dim)
                        .padding(.horizontal, small ? 11 : 16).padding(.vertical, small ? 5 : 7)
                        .background(on ? Theme.accentSoft : .clear, in: RoundedRectangle(cornerRadius: small ? 8 : 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3).background(Theme.soft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// How many requests GitHub will still answer this hour, big and plain; amber, then red, as it runs down. It flashes when requests are used.
struct RateBadge: View {
    @Environment(ViewPrefs.self) private var prefs
    let status: RateStatus
    @State private var flash = 0.0

    var body: some View {
        if status.remaining >= 0 {
            let fraction = status.limit > 0 ? Double(status.remaining) / Double(status.limit) : 1
            let tone: Color = status.remaining == 0 || fraction < 0.05 ? Theme.danger : fraction < 0.25 ? Theme.warn : Theme.text
            VStack(alignment: .trailing, spacing: 0) {
                Text(status.remaining.formatted()).font(.system(size: 22, weight: .bold)).foregroundStyle(tone).monospacedDigit()
                    .overlay { Text(status.remaining.formatted()).font(.system(size: 22, weight: .bold)).foregroundStyle(Theme.danger).monospacedDigit().opacity(flash).accessibilityHidden(true) }
                Text("of \(status.limit.formatted()) requests this hour").font(.system(size: 10.5)).foregroundStyle(Theme.faint)
            }
            .fixedSize()
            .padding(.horizontal, 12).padding(.vertical, 4)
            .background(Theme.danger.opacity(flash * 0.28), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .background(Theme.soft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .help("\(status.remaining.formatted()) of \(status.limit.formatted()) GitHub requests left this hour" + (status.reset.map { " (resets at " + $0.formatted(date: .omitted, time: .shortened) + ")" } ?? ""))
            .onChange(of: status.remaining) { old, new in
                guard new < old, old >= 0, !prefs.reduceMotion else { return }
                flash = 1
                withAnimation(.easeOut(duration: 1.1)) { flash = 0 }
            }
        }
    }
}

/// Getting a token, or going to where it is typed in. Shown wherever GitHub's allowance ran out.
struct TokenButtons: View {
    static let page = URL(string: "https://github.com/settings/tokens")!
    @Environment(AddModel.self) private var add
    @Environment(RepoDetailsModel.self) private var details
    @Environment(Navigator.self) private var nav
    var body: some View {
        Link("Create a free token", destination: TokenButtons.page).buttonStyle(OutlineButtonStyle())
        Button("Open Settings") { add.close(); details.close(); nav.showSettings(.github) }.buttonStyle(PrimaryButtonStyle()).help("Opens the GitHub section, where the token goes")
    }
}

/// One project in a list: click it for its details, or add it straight away.
struct DiscoverCard: View {
    @Environment(LibraryModel.self) private var model
    @Environment(AddModel.self) private var add
    @Environment(RepoDetailsModel.self) private var details
    @Environment(DiscoverModel.self) private var discover
    @Environment(Navigator.self) private var nav
    let item: DiscoverItem
    let showRank: Bool

    private var repo: RepoInfo { item.repo }
    private var url: URL? { RepoLinks.url(source: repo.source, owner: repo.ownerLogin, repo: repo.name) }
    private var key: String { SyncApp.makeKey(source: repo.source, owner: repo.ownerLogin, repo: repo.name) }

    var body: some View {
        let tracked = model.apps.first { $0.key == key }, saved = model.tryLater.contains { $0.key == key }
        ClickableCard(padding: EdgeInsets(top: 14, leading: showRank ? 12 : 16, bottom: 14, trailing: 14), action: { Task { await details.open(repo, existing: discover.choosingFor) } }) {
            HStack(alignment: .top, spacing: 12) {
                if showRank { rank.frame(width: 46) }
                Avatar(name: repo.name, size: 42, url: model.isDemo ? nil : repo.avatarUrl.flatMap(URL.init(string:)))
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        Text(repo.fullName).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
                        if saved { Image(systemName: "bookmark.fill").font(.system(size: 11)).foregroundStyle(Theme.accentText).help("On your try-later list") }
                    }
                    Text(isBlankText(repo.description) ? "No description" : repo.description!).font(.system(size: 12.5)).foregroundStyle(Theme.dim).lineLimit(2)
                        .frame(maxWidth: .infinity, minHeight: 34, alignment: .topLeading).padding(.top, 4)
                    HStack(spacing: 8) {
                        HStack(spacing: 5) {
                            Image(systemName: "star.fill").font(.system(size: 11)).foregroundStyle(Theme.warn)
                            Text(repo.stars.compact).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text)
                        }
                        if item.hasMacBuild == true { Pill(text: "Mac", kind: .success).help("Has a download that installs on a Mac") }
                        else if item.hasMacBuild == false { Pill(text: "No Mac download", kind: .warn).help("Its recent releases have nothing that installs on a Mac") }
                        if let l = repo.language, !l.isEmpty { Pill(text: l) }
                        if let at = item.starredAt { Text("Starred \(at.friendlyAgo)").font(.faint).foregroundStyle(Theme.faint).lineLimit(1) }
                    }
                    .fixedSize(horizontal: true, vertical: false).padding(.top, 8)
                }
                VStack(alignment: .trailing, spacing: 6) {
                    if discover.choosingFor != nil {
                        Button("Use this one") { Task { await add.open(repo: repo, existing: discover.choosingFor) } }.buttonStyle(PrimaryButtonStyle(height: 30))
                    } else if let tracked {
                        Button("In library") { nav.open(tracked) }.buttonStyle(OutlineButtonStyle(height: 30)).help("Open it in your library")
                    } else {
                        Button("Add") { Task { await add.open(repo: repo) } }.buttonStyle(PrimaryButtonStyle(height: 30)).help("Look at what it offers and add it to your library")
                    }
                    Menu { menu(tracked: tracked, saved: saved) } label: { Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.dim).frame(width: 30, height: 26).contentShape(Rectangle()) }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).help("More")
                }
                .fixedSize()
            }
        }
        .contextMenu { menu(tracked: tracked, saved: saved) }
    }

    @ViewBuilder private func menu(tracked: SyncApp?, saved: Bool) -> some View {
        Button("Details") { Task { await details.open(repo, existing: discover.choosingFor) } }
        if tracked == nil { Button(saved ? "Remove from try later" : "Save to try later") { Task { await add.toggleTryLater(repo) } } }
        Divider()
        if repo.source == "github" { Button("More from this developer") { discover.showOwner(source: repo.source, login: repo.ownerLogin) } }
        if let url { Link("Open project page", destination: url) }
    }

    private var rank: some View {
        VStack(spacing: 4) {
            Text("#\(item.rank)").font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.dim).lineLimit(1).minimumScaleFactor(0.7)
            if item.move != .none && item.move != .same {
                let (tone, soft) = item.move == .up ? (Theme.success, Theme.successSoft) : item.move == .down ? (Theme.danger, Theme.dangerSoft) : (Theme.accentText, Theme.accentSoft)
                Text(item.moveText).font(.system(size: 10.5, weight: .bold)).foregroundStyle(tone).lineLimit(1).fixedSize()
                    .padding(.horizontal, 6).padding(.vertical, 2).background(soft, in: Capsule())
                    .help(item.gainText.isEmpty ? (item.move == .new ? "New in this list" : "How its place changed") : item.gainText)
            }
            if !item.gainShort.isEmpty { Text(item.gainShort).font(.system(size: 10.5)).foregroundStyle(Theme.success).lineLimit(1).fixedSize().help(item.gainText) }
        }
    }
}

/// Who a developer is, above their projects.
struct OwnerCard: View {
    @Environment(LibraryModel.self) private var model
    let user: UserInfo

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            Avatar(name: user.displayName, size: 64, url: model.isDemo ? nil : user.avatarUrl.flatMap(URL.init(string:)))
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 10) {
                    Text(user.displayName).font(.h2).foregroundStyle(Theme.text).lineLimit(1)
                    Pill(text: user.isOrganization ? "Organization" : "Developer", kind: .accent)
                }
                if !isBlankText(user.bio) { Text(user.bio!).font(.dim).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true) }
                Text(([ "\(user.publicRepos.formatted()) public repos", "\(user.followers.compact) followers"] + (isBlankText(user.location) ? [] : [user.location!])).joined(separator: "  ·  ")).font(.faint).foregroundStyle(Theme.faint)
            }
            Spacer(minLength: 8)
            if let url = URL(string: "https://github.com/" + (user.login.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_"))) ?? "")) {
                Link("View on GitHub", destination: url).buttonStyle(OutlineButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: EdgeInsets(top: 18, leading: 20, bottom: 18, trailing: 20))
    }
}

// MARK: popovers

/// What the "?" explains.
struct RequestsHelp: View {
    let hasToken: Bool
    let openSettings: () -> Void

    static func allowance(_ hasToken: Bool) -> some View {
        Text(hasToken ? "With your token you have 5,000 requests an hour." : "Without a token you only have 60 requests an hour, so Discover will work but run out quickly. A free token raises that to 5,000 (Settings, GitHub).")
            .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
    }

    static func bullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) { Text("•"); Text(text).fixedSize(horizontal: false, vertical: true) }.font(.dim).foregroundStyle(Theme.dim)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("How Discover uses your GitHub requests").font(.h3).foregroundStyle(Theme.text)
            Self.allowance(hasToken)
            Self.bullet("Opening a category the first time takes about five searches. Searches have their own allowance and don't count here.")
            Self.bullet("“Only projects with Mac downloads” asks about each project once, then remembers it for three days.")
            Self.bullet("Light mode shows 15 projects at a time and prepares nothing ahead, for about a third of the requests.")
            Self.bullet("Below 150 requests the extras pause by themselves, so checking your apps for updates keeps working.")
            HStack(spacing: 10) {
                if !hasToken { Link("Create a free token", destination: TokenButtons.page).buttonStyle(OutlineButtonStyle()) }
                Button("Open Settings", action: openSettings).buttonStyle(OutlineButtonStyle()).help("The token is in the GitHub section")
            }.padding(.top, 4)
        }
        .padding(20).frame(width: 440, alignment: .leading)
    }
}

/// The try-later list, at hand while browsing.
struct SavedList: View {
    @Environment(LibraryModel.self) private var model
    @Environment(AddModel.self) private var add
    @Environment(Navigator.self) private var nav
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Saved to try later").font(.h3).foregroundStyle(Theme.text)
                Spacer()
                if !model.tryLater.isEmpty { Button("Open Try later") { close(); nav.show(.tryLater) }.buttonStyle(.plain).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.accentText) }
            }
            if model.tryLater.isEmpty {
                Text("Nothing saved yet. Use the “…” menu on any project and choose Save to try later.").font(.dim).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true).padding(.vertical, 8)
            } else {
                let rows = VStack(spacing: 8) { ForEach(model.tryLater.sorted { $0.savedAt > $1.savedAt }, id: \.key) { row($0) } }
                if model.tryLater.count > 6 { ScrollView { rows }.frame(height: 330) } else { rows }
            }
        }
        .padding(18).frame(width: 380, alignment: .leading)
    }

    private func row(_ item: TryLaterItem) -> some View {
        HStack(spacing: 10) {
            Avatar(name: item.repo, size: 34, url: model.isDemo ? nil : item.avatarUrl.flatMap(URL.init(string:)))
            VStack(alignment: .leading, spacing: 1) {
                Text(item.repo).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Text(LibraryLayout.category(item)).font(.faint).foregroundStyle(Theme.faint).lineLimit(1)
            }
            Spacer(minLength: 6)
            Button("Add") { close(); Task { await add.open(item) } }.buttonStyle(OutlineButtonStyle(height: 28))
            IconButton(symbol: "xmark", help: "Remove from this list", size: 28) { Task { await add.removeFromTryLater(item) } }
        }
    }
}
