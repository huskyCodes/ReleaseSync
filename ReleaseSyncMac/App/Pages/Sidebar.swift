import ReleaseSyncKit
import SwiftUI

struct Sidebar: View {
    @Environment(LibraryModel.self) private var model
    @Environment(Navigator.self) private var nav
    @Environment(InstallModel.self) private var install

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                BrandTile()
                VStack(alignment: .leading, spacing: 1) {
                    Text("ReleaseSync").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                    Text("Apps from GitHub, kept current").font(.system(size: 10.5)).foregroundStyle(Theme.faint).lineLimit(1)
                }
            }
            .padding(.horizontal, 6).padding(.top, 8).padding(.bottom, 18)

            ForEach(Page.primary) { item in
                NavButton(page: item, selected: nav.page == item, badge: badge(item)) { nav.show(item) }
            }
            Spacer(minLength: 12)
            RateCard()
            NavButton(page: .settings, selected: nav.page == .settings, badge: 0) { nav.show(.settings) }
        }
        .padding(.horizontal, 12).padding(.bottom, 12)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func badge(_ item: Page) -> Int {
        guard model.phase == .loaded else { return 0 }
        if item == .tryLater { return model.tryLater.count }
        if item == .updates { return model.apps.filter { !$0.hidden && install.facts($0, model.releases[$0.key]).hasUpdate }.count }
        return 0
    }
}

private struct NavButton: View {
    let page: Page
    let selected: Bool
    let badge: Int
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: page.symbol).font(.system(size: 14, weight: .medium)).frame(width: 24)
                    .foregroundStyle(selected ? Theme.accentText : Theme.dim)
                Text(page.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(selected ? Theme.text : Theme.dim)
                Spacer(minLength: 4)
                if badge > 0 {
                    Text("\(badge)").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 6).frame(minWidth: 20, minHeight: 20).background(Theme.accent, in: Capsule())
                }
            }
            .padding(.horizontal, 12).frame(height: 42)
            .background(selected ? Theme.accentSoft : (hovering ? Theme.soft : .clear), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(alignment: .leading) {
                if selected { Capsule().fill(Theme.accent).frame(width: 3, height: 18) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// How many requests GitHub will still answer this hour (the Windows app has the same card).
struct RateCard: View {
    @Environment(LibraryModel.self) private var model
    @Environment(Navigator.self) private var nav

    var body: some View {
        let r = model.meter.status
        if r.remaining >= 0 {
            let level: Color = r.remaining == 0 ? Theme.danger : (r.remaining < max(100, r.limit / 10) ? Theme.warn : Theme.success)
            Button { nav.show(.settings) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Circle().fill(level).frame(width: 8, height: 8)
                        Text("\(r.remaining.formatted()) of \(r.limit.formatted()) requests left").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    }
                    if let hint { Text(hint).font(.faint).foregroundStyle(Theme.faint).padding(.leading, 16).fixedSize(horizontal: false, vertical: true) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .card(radius: 11, padding: EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
            }
            .buttonStyle(.plain)
            .padding(.bottom, 8)
            .help("GitHub's allowance for this hour. Unchanged apps cost nothing to check.")
        }
    }

    private var hint: String? {
        let r = model.meter.status
        if r.remaining == 0 { return "Checking resumes when it resets" + (r.reset.map { " at " + $0.formatted(date: .omitted, time: .shortened) } ?? "") + "." }
        if r.remaining < max(100, r.limit / 10) { return "Running low. Checks will pause before it runs out." }
        return nil
    }
}
