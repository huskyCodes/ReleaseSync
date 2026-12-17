import ReleaseSyncKit
import SwiftUI

struct Sidebar: View {
    @Environment(LibraryModel.self) private var model
    @Environment(Navigator.self) private var nav
    @Environment(UpdateScheduler.self) private var scheduler
    /// Icons only.
    let compact: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                BrandTile()
                if !compact {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("ReleaseSync").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                        Text("Apps from GitHub, kept current").font(.system(size: 10.5)).foregroundStyle(Theme.faint)
                    }.lineLimit(1).fixedSize()
                }
            }
            .padding(.horizontal, 9).padding(.top, 10).padding(.bottom, 18)

            ForEach(Page.primary) { item in
                NavButton(page: item, selected: nav.page == item, badge: badge(item), compact: compact) { nav.closeDrawer(); nav.show(item) }
            }
            Spacer(minLength: 12)
            if let offer = scheduler.selfUpdate.offer {
                Button { scheduler.selfUpdate.openPage() } label: {
                    HStack(spacing: 8) { Image(systemName: "arrow.down.to.line"); if !compact { Text("Update available") } }.frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryButtonStyle(height: 40)).padding(.bottom, 8)
                .help("ReleaseSync \(offer.version) is available. Opens its release page in your browser.")
                .accessibilityLabel("ReleaseSync \(offer.version) is available")
            }
            if !compact { RateCard() }
            HStack(spacing: 4) {
                NavButton(page: .settings, selected: nav.page == .settings, badge: 0, compact: compact) { nav.closeDrawer(); nav.show(.settings) }
                if !compact { IconButton(symbol: "sidebar.left", help: "Collapse sidebar", action: toggle) }
            }
            if !compact {
                Text("Version \(SelfUpdate.appVersion)").font(.system(size: 11)).foregroundStyle(Theme.faint).frame(maxWidth: .infinity, alignment: .trailing).padding(.top, 4).padding(.trailing, 8)
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 12)
        .titleBarPadding()
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func badge(_ item: Page) -> Int {
        guard model.phase == .loaded else { return 0 }
        return item == .tryLater ? model.tryLater.count : (item == .updates ? scheduler.waiting.count : 0)
    }
}

private struct NavButton: View {
    let page: Page
    let selected: Bool
    let badge: Int
    let compact: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: page.symbol).font(.system(size: 15, weight: .medium)).frame(width: 24)
                    .foregroundStyle(selected ? Theme.accentText : Theme.dim)
                    .overlay(alignment: .topTrailing) {
                        if compact && badge > 0 { Circle().fill(Theme.accent).strokeBorder(Theme.surface, lineWidth: 2).frame(width: 10, height: 10).offset(x: 4, y: -3) }
                    }
                if !compact {
                    Text(page.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(selected ? Theme.text : Theme.dim).lineLimit(1)
                    Spacer(minLength: 4)
                    if badge > 0 {
                        Text("\(badge)").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.onAccent)
                            .padding(.horizontal, 6).frame(minWidth: 20, minHeight: 20).background(Theme.accent, in: Capsule())
                    }
                }
            }
            .padding(.horizontal, 12).frame(maxWidth: .infinity, alignment: .leading).frame(height: 42)
            .background(selected ? Theme.accentSoft : (hovering ? Theme.soft : .clear), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(alignment: .leading) {
                if selected { Capsule().fill(Theme.accent).frame(width: 3, height: 18) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
        .onHover { hovering = $0 }
        .help(page == .scan ? "Scan this Mac for apps that come from GitHub" : page.title)
        .accessibilityLabel(badge > 0 ? "\(page.title), \(badge)" : page.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// How many requests GitHub will still answer this hour, and for whom (the Windows app has the same card). A click goes to the token.
struct RateCard: View {
    @Environment(LibraryModel.self) private var model
    @Environment(ViewPrefs.self) private var prefs
    @Environment(Navigator.self) private var nav
    @State private var hasToken = false

    var body: some View {
        let r = model.meter.status
        let level: Color = r.remaining == 0 ? Theme.danger : (r.remaining > 0 && r.remaining < max(5, r.limit / 10) ? Theme.warn : Theme.success)
        Button { nav.closeDrawer(); nav.showSettings(.github) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Circle().fill(level).frame(width: 8, height: 8)
                    Text(Self.text(r, login: prefs.gitHubLogin, hasToken: hasToken)).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
                }
                if let hint = Self.hint(r, hasToken: hasToken) { Text(hint).font(.faint).foregroundStyle(Theme.faint).padding(.leading, 16).fixedSize(horizontal: false, vertical: true) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(radius: 11, padding: EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.bottom, 8)
        .help("GitHub API usage. Click to manage your token.")
        .task(id: prefs.gitHubLogin + "\(r.limit)") { hasToken = await model.hasSecret(SecretTarget.gitHubToken) || r.limit > 60 }
    }

    static func text(_ r: RateStatus, login: String, hasToken: Bool) -> String {
        let who = !login.isEmpty && hasToken ? "@" + login : nil
        if r.remaining < 0 { return who ?? (hasToken ? "Token saved" : "Not signed in") }
        return "\(who ?? (hasToken ? "Token" : "Anonymous"))  ·  \(r.remaining.formatted())/\(r.limit.formatted())"
    }

    static func hint(_ r: RateStatus, hasToken: Bool) -> String? {
        if r.remaining == 0 { return "Checking resumes when it resets" + (r.reset.map { " at " + $0.formatted(date: .omitted, time: .shortened) } ?? "") + "." }
        if !hasToken { return "Add a token for 5,000 requests/hour" }
        return r.remaining < 0 ? nil : "Requests left this hour"
    }
}
