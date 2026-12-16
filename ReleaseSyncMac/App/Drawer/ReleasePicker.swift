import ReleaseSyncKit
import SwiftUI

/// Every version of an app: choose one and a file, read what's new in it, then install it, roll back to it, or just download it.
struct ReleasePicker: View {
    @Environment(InstallModel.self) private var install
    @Environment(LibraryModel.self) private var model
    @Environment(AppActions.self) private var actions
    let facts: ReleaseFacts
    @State private var tag: String?
    @State private var fileName: String?

    private static let best = ""

    var body: some View {
        let pick = ReleasePick(facts: facts, tag: tag, fileName: fileName), app = facts.app
        if pick.releases.isEmpty {
            Text("No releases to choose from yet.").font(.dim).foregroundStyle(Theme.dim).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                caption("Version").padding(.bottom, 5)
                SortMenu(choices: pick.releases.map { (pick.label($0), $0.tag) }, selection: Binding(get: { pick.selected?.tag ?? "" }, set: { tag = $0; fileName = nil }), help: "Version", width: nil)
                ScrollView {
                    Text(pick.notesText).font(.system(size: 12)).foregroundStyle(Theme.dim).lineSpacing(3).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                }
                .frame(maxHeight: 110).fixedSize(horizontal: false, vertical: true)
                .background(Theme.input, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
                .padding(.top, 10)
                if pick.files.count > 1 {
                    caption("File").padding(.top, 12).padding(.bottom, 5)
                    SortMenu(choices: [("Automatic (best match for this Mac)", Self.best)] + pick.files.map { (ReleasePick.label($0), $0.name) },
                             selection: Binding(get: { pick.pickedFile?.name ?? Self.best }, set: { fileName = $0 == Self.best ? nil : $0 }), help: "File", width: nil)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    caption(pick.fileText).foregroundStyle(pick.file == nil ? Theme.warn : Theme.faint).fixedSize(horizontal: false, vertical: true)
                    if pick.file == nil, let page = pick.page { Button("Open its page") { actions.openLink(page) }.buttonStyle(LinkStyle()) }
                }
                .padding(.top, 8)
                if let file = pick.file, let chosen = pick.selected {
                    let busy = install.progress(for: app.key) != nil
                    ChipFlow(spacing: 8) {
                        Button(pick.installText) { Task { await install.install(app, info: facts.info, tag: chosen.tag, asset: pick.pickedFile) } }.buttonStyle(PrimaryButtonStyle(height: 34))
                        Button { Task { await install.downloadOnly(app, tag: chosen.tag, asset: file) } } label: { Label("Download file only", systemImage: "arrow.down.to.line") }
                            .buttonStyle(SoftButtonStyle()).help("Download only, don't install")
                    }
                    .disabled(busy).padding(.top, 12)
                }
            }
        }
    }

    private func caption(_ text: String) -> Text { Text(text).font(.faint).foregroundStyle(Theme.faint) }
}

/// Words that act as a link (Windows `LinkButton`).
struct LinkStyle: ButtonStyle {
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accentText).opacity(hovering || configuration.isPressed ? 0.7 : 1).contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}
