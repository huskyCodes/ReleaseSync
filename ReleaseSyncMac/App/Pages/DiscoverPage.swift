import ReleaseSyncKit
import SwiftUI

/// Discover (the Windows `DiscoverView`): browsing by kind of list and category, your stars, what a search found, and one developer's projects.
struct DiscoverPage: View {
    @Environment(DiscoverModel.self) private var discover
    @Environment(LibraryModel.self) private var model
    @Environment(ViewPrefs.self) private var prefs
    @Environment(Navigator.self) private var nav
    @State private var showHelp = false
    @State private var showSaved = false
    @State private var nudgeDismissed = false

    private var mode: DiscoverMode { prefs.discoverMode }
    private var browsing: Bool { discover.showing == .browse }
    /// Ranks and movement only mean something in the lists ranked by stars.
    private var ranked: Bool { browsing && mode != .featured && mode != .starred }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header.padding(.bottom, 16)
                if let app = discover.choosingFor { choosing(app).padding(.bottom, 16) }
                if browsing {
                    if !prefs.discoverIntroSeen { intro.padding(.bottom, 16) }
                    else if !discover.hasToken && !nudgeDismissed { tokenNudge.padding(.bottom, 16) }
                }
                if let warning = rateWarning { warningBar(warning).padding(.bottom, 16) }
                if browsing { browseControls }
                else if case .search = discover.showing { searchControls.padding(.bottom, 14) }
                else if let profile = discover.profile { OwnerCard(user: profile).padding(.bottom, 18) }
                results
            }
            .padding(.horizontal, Theme.pagePadding).padding(.top, 14).padding(.bottom, 32)
        }
        .onAppear { discover.appeared() }
        .task { await discover.refreshToken() }
    }

    // MARK: header

    private var title: String {
        switch discover.showing {
        case .browse: return "Discover"
        case .search(let text): return "Results for “\(text)”"
        case .owner(let login): return "More from \(discover.profile?.displayName ?? login)"
        }
    }

    private var subtitle: String {
        switch discover.showing {
        case .browse: return mode.blurb
        case .search: return discover.total > 0 ? "\(discover.total.formatted()) \(discover.total == 1 ? "repository" : "repositories")" : discover.status
        case .owner(let login): return discover.isBusy && discover.items.isEmpty ? discover.status : "Every public project by \(login), the most recently worked on first."
        }
    }

    private var header: some View {
        // the counter and buttons sit beside the title, or under it in a narrow window
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) { titles.frame(minWidth: 260, idealWidth: 260, maxWidth: .infinity, alignment: .leading); headerButtons }
            VStack(alignment: .leading, spacing: 12) { titles; headerButtons }
        }
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.h1).foregroundStyle(Theme.text).lineLimit(2)
            Text(subtitle).font(.dim).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var headerButtons: some View {
        HStack(alignment: .top, spacing: 10) {
            RateBadge(status: model.meter.status)
            IconButton(symbol: "questionmark.circle", help: "How Discover uses your GitHub requests", size: 36) { showHelp.toggle() }
                .popover(isPresented: $showHelp, arrowEdge: .bottom) { RequestsHelp(hasToken: discover.hasToken) { showHelp = false; nav.showSettings(.github) } }
            if browsing {
                Button { showSaved.toggle() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "bookmark").font(.system(size: 13))
                        Text("Try later").fixedSize()
                        if !model.tryLater.isEmpty {
                            Text("\(model.tryLater.count)").font(.system(size: 11, weight: .bold)).foregroundStyle(.white).padding(.horizontal, 6).frame(minWidth: 20, minHeight: 20).background(Theme.accent, in: Capsule())
                        }
                    }
                }
                .buttonStyle(OutlineButtonStyle(height: 36)).help("Projects you saved to look at later")
                .popover(isPresented: $showSaved, arrowEdge: .bottom) { SavedList { showSaved = false } }
                IconButton(symbol: "arrow.clockwise", help: mode == .starred ? "Sync your stars again" : "Refresh these lists", size: 36) { if mode == .starred { discover.syncStars() } else { discover.load(force: true) } }
                    .disabled(discover.isBusy)
            } else {
                Button { discover.backToBrowse() } label: { Label("Back to browse", systemImage: "chevron.left").fixedSize() }.buttonStyle(OutlineButtonStyle(height: 36))
            }
        }
    }

    // MARK: controls

    @ViewBuilder private var browseControls: some View {
        let modes = SegTabs(options: DiscoverMode.allCases.map { ($0.title, $0) }, selection: Binding(get: { mode }, set: { discover.setMode($0) })).fixedSize()
        let compare = SegTabs(options: [("Since yesterday", false), ("Since last week", true)], selection: Binding(get: { prefs.discoverCompareWeek }, set: { discover.setCompare(week: $0) }), small: true).fixedSize()
            .help("Compare with an earlier ranking to show movement")
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { modes; Spacer(minLength: 8); if ranked { compare } }
                VStack(alignment: .leading, spacing: 10) { modes; if ranked { compare } }
                VStack(alignment: .leading, spacing: 10) { ScrollView(.horizontal, showsIndicators: false) { modes }; if ranked { compare } }
            }
            if mode == .starred { starsCard }
            else { ChipStrip { ForEach(DiscoverCatalog.categories) { c in Chip(title: c.title, selected: prefs.discoverCategory == c.key) { discover.setCategory(c.key) } } } }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { macOnly; Spacer(minLength: 8); statusText; lightFull }
                VStack(alignment: .leading, spacing: 8) { HStack(spacing: 14) { macOnly; Spacer(minLength: 8); lightFull }; statusLines }
                VStack(alignment: .leading, spacing: 8) { macOnly; lightFull; statusLines }
            }
        }
        .padding(.bottom, 14)
    }

    private var macOnly: some View {
        HStack(spacing: 8) {
            Toggle(isOn: Binding(get: { prefs.discoverMacOnly }, set: { discover.setMacOnly($0) })) {
                Text("Only projects with Mac downloads").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
            }
            .toggleStyle(.checkbox).disabled(mode == .featured)
            .help(mode == .featured ? "Hand-picked projects are always shown" : "Each project is checked once for a .dmg, .pkg or .zip made for macOS (about one request each, remembered for three days)")
            if prefs.discoverMacOnly && !discover.hasToken && mode != .featured { Text("·  needs a GitHub token").font(.faint).foregroundStyle(Theme.faint) }
        }
        .fixedSize()
    }

    private var statusLines: some View { Text(discover.status).font(.faint).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true) }
    private var statusText: some View { Text(discover.status).font(.faint).foregroundStyle(Theme.faint).lineLimit(1).fixedSize(horizontal: true, vertical: false) }

    private var lightFull: some View {
        SegTabs(options: [("Full", false), ("Light", true)], selection: Binding(get: { prefs.discoverLight }, set: { discover.setLight($0) }), small: true).fixedSize()
            .help("Full: 36 per list, other tabs prepared ahead.  Light: 15 per list, fewest requests.")
    }

    private var starsCard: some View {
        @Bindable var prefs = prefs
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { starsUser; Spacer(minLength: 8); starsFilter }
            VStack(alignment: .leading, spacing: 10) { starsUser; starsFilter }
        }
        .padding(.horizontal, 16).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }

    private var starsUser: some View {
        @Bindable var prefs = prefs
        return HStack(spacing: 10) {
            Image(systemName: "star.fill").foregroundStyle(Theme.warn)
            Text("GitHub username").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
            TextField("your-username", text: $prefs.starsUser).textFieldStyle(.plain).font(.system(size: 13)).onSubmit { discover.syncStars() }
                .padding(.horizontal, 12).frame(width: 170, height: 34).background(Theme.input, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            Button("Sync stars") { discover.syncStars() }.buttonStyle(PrimaryButtonStyle(height: 34)).disabled(discover.isBusy)
                .help("Stars are public, so this works without a token. It takes one request for every 100 stars.")
        }
        .fixedSize()
    }

    private var starsFilter: some View { SearchBox(prompt: "Filter your stars…", text: Binding(get: { discover.starsQuery }, set: { discover.setStarsQuery($0) }), width: 220) }

    private var searchControls: some View {
        HStack(spacing: 12) {
            SegTabs(options: DiscoverModel.SearchSort.allCases.map { ($0.rawValue, $0) }, selection: Binding(get: { discover.searchSort }, set: { discover.setSearchSort($0) }), small: true).fixedSize()
            Spacer(minLength: 0)
            if discover.isBusy && !discover.items.isEmpty { ProgressView().controlSize(.small) }
        }
    }

    // MARK: notices

    private func choosing(_ app: ScannedApp) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "link").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.accentText)
            VStack(alignment: .leading, spacing: 2) {
                Text("Choosing the right project for “\(app.name)”").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text)
                Text("Pick the correct one below and press “Use this one”. Your copy stays where it is.").font(.dim).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Cancel") { discover.backToBrowse(); nav.show(.scan) }.buttonStyle(OutlineButtonStyle(height: 32))
        }
        .padding(.horizontal, 16).padding(.vertical, 12).background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var rateWarning: String? {
        let r = model.meter.status
        guard r.remaining >= 0, r.limit > 0, r.remaining == 0 || Double(r.remaining) / Double(r.limit) < 0.05 else { return nil }
        let when = r.reset.map { $0.formatted(date: .omitted, time: .shortened) } ?? "the top of the hour"
        return r.remaining == 0 ? "You have used all your GitHub requests for this hour. Update checks and Discover resume at \(when)."
                                : "Only \(r.remaining.formatted()) requests left this hour (resets at \(when)). Discover has paused its extras so ReleaseSync can still check your apps for updates. Keep some in reserve."
    }

    private func warningBar(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger).padding(.top, 2)
            Text(text).font(.system(size: 13)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14).padding(.vertical, 11).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.dangerSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var tokenNudge: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { nudgeText.frame(minWidth: 380, idealWidth: 380, maxWidth: .infinity, alignment: .leading); nudgeButtons; nudgeClose }
            VStack(alignment: .leading, spacing: 10) { HStack(alignment: .top, spacing: 12) { nudgeText.frame(maxWidth: .infinity, alignment: .leading); nudgeClose }; HStack(spacing: 10) { nudgeButtons } }
        }
        .padding(.horizontal, 14).padding(.vertical, 9).background(Theme.warnSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var nudgeText: some View {
        HStack(spacing: 12) {
            Image(systemName: "key.fill").foregroundStyle(Theme.warn)
            Text("You are browsing without a GitHub token, so GitHub allows only 60 requests an hour and Discover can run out in a few clicks, leaving none for update checks. A free token raises that to 5,000.")
                .font(.system(size: 13)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var nudgeButtons: some View {
        Link("Create a free token", destination: TokenButtons.page).buttonStyle(OutlineButtonStyle(height: 30))
        Button("Add it") { nav.showSettings(.github) }.buttonStyle(OutlineButtonStyle(height: 30)).help("Opens Settings, where the token goes")
    }

    private var nudgeClose: some View { IconButton(symbol: "xmark", help: "Not now") { nudgeDismissed = true } }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "info.circle").foregroundStyle(Theme.accentText)
                Text("Before you browse: Discover uses your GitHub request allowance").font(.h3).foregroundStyle(Theme.text)
            }
            RequestsHelp.allowance(discover.hasToken)
            ForEach(["The first time you open a category takes about 100 to 250 requests if you only want projects with Mac downloads. After that it is remembered: lists for hours, the Mac check for three days.",
                     "Hiding projects without a Mac download checks each one once. The other tabs of the category are prepared while you look at this one.",
                     "The counter at the top right shows what is left this hour. It flashes when requests are used, and turns amber, then red, as it runs down."], id: \.self) { RequestsHelp.bullet($0) }
            if !discover.hasToken {
                HStack(spacing: 10) {
                    Link("Create a free token", destination: TokenButtons.page).buttonStyle(OutlineButtonStyle())
                    Button("I have one, add it") { nav.showSettings(.github) }.buttonStyle(OutlineButtonStyle())
                    Text("Free, takes a minute, needs no special permissions.").font(.faint).foregroundStyle(Theme.faint)
                }.padding(.top, 4)
            }
            HStack(spacing: 10) {
                Button("Got it") { prefs.discoverIntroSeen = true }.buttonStyle(PrimaryButtonStyle())
                Button("Use light mode") { prefs.discoverIntroSeen = true; discover.useLightMode() }.buttonStyle(OutlineButtonStyle()).help("About a third of the requests")
            }.padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: EdgeInsets(top: 18, leading: 20, bottom: 18, trailing: 20))
    }

    // MARK: results

    @ViewBuilder private var results: some View {
        if let error = discover.error, discover.items.isEmpty {
            EmptyMessage(symbol: discover.limitReached ? "hourglass" : "exclamationmark.triangle", title: discover.limitReached ? "Out of requests for now" : "That didn't work", message: error) {
                HStack(spacing: 10) {
                    if discover.limitReached && !discover.hasToken { TokenButtons() }
                    Button("Try again") { discover.tryAgain() }.buttonStyle(OutlineButtonStyle())
                }
            }.frame(minHeight: 260)
        } else if let notice = discover.notice, discover.items.isEmpty {
            EmptyMessage(symbol: mode == .starred && browsing ? "star" : "magnifyingglass", title: mode == .starred && browsing && !discover.hasStars ? "Bring in your stars" : "Nothing to show", message: notice) {
                if !browsing { Button("Back to browse") { discover.backToBrowse() }.buttonStyle(OutlineButtonStyle()) }
            }.frame(minHeight: 260)
        } else if discover.items.isEmpty && discover.isBusy {
            VStack(spacing: 14) { ProgressView(); Text(discover.status).font(.dim).foregroundStyle(Theme.dim) }.frame(maxWidth: .infinity, minHeight: 260)
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: Theme.wideMin, maximum: .infinity), spacing: Theme.panelGap, alignment: .top)], spacing: Theme.panelGap) {
                ForEach(discover.items) { DiscoverCard(item: $0, showRank: ranked) }
            }
            if let error = discover.error { Text(error).font(.dim).foregroundStyle(Theme.warn).frame(maxWidth: .infinity).padding(.top, 16) }
            if discover.canLoadMore || (discover.isBusy && !discover.items.isEmpty) {
                HStack { Spacer()
                    if discover.isBusy { ProgressView().controlSize(.small) } else { Button("Load more") { discover.loadMore() }.buttonStyle(OutlineButtonStyle(height: 36)) }
                    Spacer() }.padding(.top, 20)
            }
        }
    }
}
