import SwiftUI

struct ActivityPage: View {
    @Environment(ActivityLog.self) private var log

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                PageHeader(title: "Activity", subtitle: "Everything ReleaseSync has done this session: checks, installs and problems.")
                Button("Clear") { log.clear() }.buttonStyle(SoftButtonStyle()).disabled(log.entries.isEmpty)
            }
            .padding(.horizontal, Theme.pagePadding).padding(.top, 14).padding(.bottom, 10)
            if log.entries.isEmpty {
                EmptyMessage(symbol: "clock.arrow.circlepath", title: "Nothing yet", message: "Update checks and installs will show up here.").padding(.bottom, 60)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(log.days, id: \.day) { group in
                            Text(Self.title(group.day)).font(.label).foregroundStyle(Theme.faint).padding(.top, 10)
                            ForEach(group.entries) { EntryRow(entry: $0) }
                        }
                    }
                    .padding(.horizontal, Theme.pagePadding).padding(.bottom, 32)
                }
            }
        }
    }

    static func title(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "TODAY" }
        if calendar.isDateInYesterday(day) { return "YESTERDAY" }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide)).uppercased()
    }
}

private struct EntryRow: View {
    let entry: ActivityLog.Entry

    private var icon: (symbol: String, color: Color, name: String) {
        switch entry.kind {
        case .info: ("info.circle", Theme.accentText, "Information")
        case .success: ("checkmark.circle.fill", Theme.success, "Done")
        case .warn: ("exclamationmark.triangle.fill", Theme.warn, "Warning")
        case .error: ("xmark.octagon.fill", Theme.danger, "Problem")
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon.symbol).font(.system(size: 14)).foregroundStyle(icon.color).frame(width: 18).accessibilityLabel(icon.name)
            Text(entry.text).font(.system(size: 13)).foregroundStyle(Theme.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 16)
            Text(entry.at.formatted(date: .omitted, time: .standard)).font(.faint).monospacedDigit().foregroundStyle(Theme.faint).fixedSize()
        }
        .card(radius: 10, padding: EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14))
    }
}
