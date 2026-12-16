import ReleaseSyncKit
import SwiftUI

/// The small heading above each part of the details.
struct DrawerLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.label).foregroundStyle(Theme.faint).accessibilityAddTraits(.isHeader) }
}

/// A short remark in a box: plain, or a problem in red with the buttons that fix it.
struct DrawerNote<Actions: View>: View {
    let text: String
    var symbol: String?
    var isProblem = false
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            if let symbol { Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(isProblem ? Theme.danger : Theme.dim) }
            VStack(alignment: .leading, spacing: 10) {
                Text(text).font(.system(size: 12.5)).foregroundStyle(isProblem ? Theme.text : Theme.dim).lineSpacing(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                actions()
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11).frame(maxWidth: .infinity, alignment: .leading)
        .background(isProblem ? Theme.dangerSoft : Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.bottom, 18)
    }
}

extension DrawerNote where Actions == EmptyView {
    init(text: String, symbol: String? = nil, isProblem: Bool = false) { self.init(text: text, symbol: symbol, isProblem: isProblem) { EmptyView() } }
}

/// A box to type in that saves what was typed when the person moves on, as the Windows app does. Give it an `id` per app, so that what was
/// typed for one is saved to that one.
struct SavedField: View {
    let hint: String
    let saved: String
    var tall = false
    let save: (String) -> Void
    @State private var text = ""
    @State private var loaded = ""
    @FocusState private var typing: Bool

    var body: some View {
        Group {
            if tall {
                TextEditor(text: $text).scrollContentBackground(.hidden).frame(minHeight: 48, maxHeight: 120).fixedSize(horizontal: false, vertical: true).padding(.vertical, 8).padding(.horizontal, -5)
                    .overlay(alignment: .topLeading) { if text.isEmpty { Text(hint).foregroundStyle(Theme.faint).padding(.top, 8).allowsHitTesting(false) } }
            } else { TextField(hint, text: $text, prompt: Text(hint).foregroundStyle(Theme.faint)).textFieldStyle(.plain).frame(height: 36).onSubmit(commit) }
        }
        .font(.system(size: 12.5)).foregroundStyle(Theme.text).focused($typing)
        .padding(.horizontal, 12)
        .background(Theme.input, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(typing ? Theme.accent : Theme.line, lineWidth: 1))
        .onAppear { load() }
        .onChange(of: saved) { _, _ in if !typing { load() } }
        .onChange(of: typing) { _, now in if !now { commit() } }
        .onDisappear(perform: commit)
    }

    private func load() { text = saved; loaded = saved }
    private func commit() {
        guard text != loaded else { return }
        loaded = text
        save(text)
    }
}

/// The kept earlier versions of an app, each with a way back to it.
struct BackupList: View {
    let backups: [InstallModel.Backup]
    let restore: (InstallModel.Backup) -> Void
    let openFolder: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(backups) { b in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Before an update" + (b.version.isEmpty ? "" : "  ·  \(b.version)")).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                        Text(Timestamp(b.date).friendlyAgo).font(.faint).foregroundStyle(Theme.faint)
                    }
                    Spacer(minLength: 8)
                    Button("Restore") { restore(b) }.buttonStyle(SoftButtonStyle())
                }
                .card(radius: 10, padding: EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 10))
            }
            if let folder = backups.first?.url.deletingLastPathComponent() { Button("Open the backups folder") { openFolder(folder) }.buttonStyle(LinkStyle()).padding(.top, 2) }
        }
    }
}
