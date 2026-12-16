import ReleaseSyncKit
import SwiftUI

/// The Install / Update button of an app, or how far along it is while it works.
struct InstallButton: View {
    @Environment(InstallModel.self) private var install
    let app: SyncApp
    let facts: ReleaseFacts
    var compact = false

    var body: some View {
        if let p = install.progress(for: app.key) {
            HStack(spacing: 8) {
                if let f = p.fraction { ProgressView(value: f).frame(width: compact ? 60 : 90) } else { ProgressView().controlSize(.small) }
                Text(p.text).font(.faint).foregroundStyle(Theme.faint).lineLimit(1)
            }
        } else if let title = facts.actionText {
            Button(title) { Task { await install.install(app, info: facts.info) } }
                .buttonStyle(PrimaryButtonStyle(height: 28))
                .help(facts.macAsset.map { "Downloads \($0.name)" } ?? "")
        }
    }
}

/// The question shown when an install needs the person's say-so (an app that isn't signed, or one that is open).
struct InstallQuestionAlert: ViewModifier {
    @Environment(InstallModel.self) private var install

    func body(content: Content) -> some View {
        let q = install.question
        content.alert(title(q), isPresented: Binding(get: { q != nil }, set: { if !$0 { install.answer(false) } }), presenting: q) { q in
            switch q.kind {
            case .unsigned: Button("Install anyway") { install.answer(true) }; Button("Cancel", role: .cancel) { install.answer(false) }
            case .quitApp: Button("Quit it and go on") { install.answer(true) }; Button("Cancel", role: .cancel) { install.answer(false) }
            }
        } message: { q in
            switch q.kind {
            case .unsigned(let findings):
                Text("ReleaseSync checked \(q.appTitle) and found that " + findings.joined(separator: ", and ") + ". macOS may ask you to confirm the first time you open it. Only go on if you trust where it came from.")
            case .quitApp(let name): Text("\(name) is open. ReleaseSync can quit it, which closes it without saving anything you haven't saved.")
            }
        }
    }

    private func title(_ q: InstallModel.Question?) -> String {
        guard let q else { return "" }
        switch q.kind {
        case .unsigned: return "Install \(q.appTitle)?"
        case .quitApp: return "Quit \(q.appTitle)?"
        }
    }
}

extension View { func installQuestions() -> some View { modifier(InstallQuestionAlert()) } }
