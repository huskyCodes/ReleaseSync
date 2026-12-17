import ReleaseSyncKit
import SwiftUI

/// What a question says and which answers it offers (the words, apart from the window, so they can be tested).
struct InstallQuestionWords {
    var title: String
    var message: String
    /// What the checks found, as a list.
    var findings: [String] = []
    /// A license to read before saying yes.
    var license: String?
    var ok: String
    /// The "yes, and…" answer, when there is one.
    var more: String?
    /// What the main button answers, and what the one below it does.
    var okAnswer = InstallAnswer.yes, moreAnswer = InstallAnswer.yesAndMore
    /// Something that shouldn't be agreed to by pressing Return without reading.
    var careful = false

    init(_ kind: InstallQuestion, app: String) {
        switch kind {
        case .findings(let list, let canTrust):
            title = "Install \(app) anyway?"; findings = list; ok = "Install anyway"; careful = true
            message = canTrust ? "ReleaseSync checked the download before installing it, and found:" : "ReleaseSync checked the download before installing it, and found something you should look at first:"
            more = canTrust ? "Install and don't ask again for this app" : nil
        case .quitApp(let name, let canReopen):
            title = "\(name) is open"; ok = "Quit it and go on"
            if canReopen { ok = "Quit it, and open it again after"; okAnswer = .yesAndMore; moreAnswer = .yes }
            message = "ReleaseSync has to close \(name) first. It is asked to quit the normal way, so it can still ask you about unsaved work."
            more = canReopen ? "Quit it and leave it closed" : nil
        case .license(let text):
            title = "The license of \(app)"; license = text; ok = "Agree"; message = "\(app) comes with a license you have to agree to before it can be installed."
        case .package(let list):
            title = "Open the installer of \(app)?"; findings = list; ok = list.isEmpty ? "Open the installer" : "Open it anyway"; careful = !list.isEmpty
            message = "\(app) comes as an installer package. macOS Installer takes you through it, and may ask for your password. ReleaseSync waits until it is done and then looks for the app it installed."
                + (list.isEmpty ? "" : " Before you go on, ReleaseSync checked the package and found:")
        }
    }

    /// Under the findings: what they mean.
    var footnote: String? { findings.isEmpty ? nil : "Only go on if you trust where it came from. macOS may ask you to confirm the first time you open it." }
}

/// The question shown when an install needs the person's say-so.
struct InstallQuestionDialog: View {
    let words: InstallQuestionWords
    let answer: (InstallAnswer) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(words.title).font(.system(size: 19, weight: .semibold)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
            Text(words.message).font(.system(size: 13)).foregroundStyle(Theme.dim).lineSpacing(2).fixedSize(horizontal: false, vertical: true).padding(.top, 10)
            if !words.findings.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(words.findings, id: \.self) { finding in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(Theme.warn).accessibilityHidden(true)
                            Text(finding.prefix(1).uppercased() + finding.dropFirst()).font(.system(size: 13)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.top, 14)
            }
            if let note = words.footnote { Text(note).font(.system(size: 13)).foregroundStyle(Theme.dim).lineSpacing(2).fixedSize(horizontal: false, vertical: true).padding(.top, 14) }
            if let license = words.license {
                ScrollView { Text(license).font(.system(size: 12)).foregroundStyle(Theme.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12) }
                    .frame(height: 280).background(Theme.input, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line, lineWidth: 1)).padding(.top, 14)
            }
            if let more = words.more {
                VStack(alignment: .trailing, spacing: 8) {
                    main
                    Button(more) { answer(words.moreAnswer) }.buttonStyle(LinkStyle())
                }
                .frame(maxWidth: .infinity, alignment: .trailing).padding(.top, 24)
            } else { main.padding(.top, 24) }
        }
        .padding(EdgeInsets(top: 26, leading: 28, bottom: 22, trailing: 28))
        .frame(width: words.license == nil ? 460 : 560)
        .background(Theme.surface)
    }

    private var main: some View {
        HStack(spacing: 10) {
            Spacer()
            Button("Cancel") { answer(.no) }.buttonStyle(SoftButtonStyle()).keyboardShortcut(.cancelAction)
            if words.careful { Button(words.ok) { answer(words.okAnswer) }.buttonStyle(OutlineButtonStyle()) }
            else { Button(words.ok) { answer(words.okAnswer) }.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction) }
        }
    }
}

private struct InstallQuestions: ViewModifier {
    @Environment(InstallModel.self) private var install

    func body(content: Content) -> some View {
        // the answer goes to the question that was on screen, so a window that closes late can't answer the next one
        let shown = install.question?.id
        content.sheet(item: Binding(get: { install.question }, set: { if $0 == nil, let shown { install.answer(.no, to: shown) } })) { q in
            InstallQuestionDialog(words: InstallQuestionWords(q.kind, app: q.appTitle)) { install.answer($0, to: q.id) }
        }
    }
}

extension View { func installQuestions() -> some View { modifier(InstallQuestions()) } }
