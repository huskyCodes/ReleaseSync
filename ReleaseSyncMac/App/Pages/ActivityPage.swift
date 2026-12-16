import AppKit
import ReleaseSyncKit
import SwiftUI

struct ActivityPage: View {
    @Environment(ActivityLog.self) private var log

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                PageHeader(title: "Activity", subtitle: log.entries.isEmpty ? "Nothing yet" : "\(log.entries.count) event\(log.entries.count == 1 ? "" : "s") since ReleaseSync opened")
                Spacer()
                Button("Clear") { log.clear() }.buttonStyle(OutlineButtonStyle()).disabled(log.entries.isEmpty)
            }
            .padding(.horizontal, Theme.pagePadding).padding(.top, 14).padding(.bottom, 16)
            if log.entries.isEmpty {
                EmptyMessage(symbol: "clock.arrow.circlepath", title: "Nothing has happened yet", message: "Update checks, installs and removals are listed here, newest first.")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(log.entries.reversed()) { e in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(e.at.formatted(date: .omitted, time: .standard)).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Theme.faint)
                                Circle().fill(color(e.kind)).frame(width: 7, height: 7)
                                Text(e.text).font(.system(size: 13)).foregroundStyle(Theme.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 7)
                            Divider().overlay(Theme.line.opacity(0.5))
                        }
                    }
                    .padding(.horizontal, Theme.pagePadding).padding(.bottom, 32)
                }
            }
        }
    }

    private func color(_ k: ActivityLog.Entry.Kind) -> Color {
        switch k { case .info: return Theme.faint; case .success: return Theme.success; case .warn: return Theme.warn; case .error: return Theme.danger }
    }
}
