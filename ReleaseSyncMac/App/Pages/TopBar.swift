import ReleaseSyncKit
import SwiftUI

struct TopBar: View {
    @Environment(LibraryModel.self) private var model
    @Environment(Toasts.self) private var toasts
    @Environment(AddModel.self) private var add
    @State private var text = ""

    private var buttonText: String {
        if model.isBusy { return "Syncing…" }
        if model.isChecking, let p = model.checkProgress { return "Checking \(p.done)/\(p.total)" }
        return "Check for updates"
    }

    var body: some View {
        HStack(spacing: 14) {
            // the search-and-add box: a link or owner/repo shows the project; anything else searches GitHub
            HStack(spacing: 0) {
                Image(systemName: "magnifyingglass").font(.system(size: 14)).foregroundStyle(Theme.faint).frame(width: 46)
                TextField("Search GitHub, or paste a repository link to add it…", text: $text)
                    .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(Theme.text)
                    .onSubmit { let t = text; text = ""; Task { await add.open(t) } }
                if !text.isEmpty { Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.faint) }.buttonStyle(.plain).padding(.trailing, 14) }
            }
            .frame(height: 44)
            .background(Theme.input, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            .frame(maxWidth: 760)
            .help("Search GitHub, or paste a link or owner/repo and press Return")

            Spacer(minLength: 0)

            Button { Task { await checkNow(model, toasts) } } label: {
                HStack(spacing: 8) {
                    if model.isBusy || model.isChecking { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .medium)) }
                    Text(buttonText)
                }
            }
            .buttonStyle(OutlineButtonStyle(height: 44))
            .disabled(model.isBusy || model.isChecking)
            .help("Check your library and your apps for changes (⌘R)")
        }
        .padding(.horizontal, 28).padding(.top, 16).padding(.bottom, 6)
    }
}

/// The top bar's button: brings the library up to date, then looks for new releases of its apps, and says how it went.
@MainActor
func checkNow(_ model: LibraryModel, _ toasts: Toasts) async {
    await syncNow(model, toasts, quiet: true)
    guard model.phase == .loaded, let summary = await model.checkForUpdates(manual: true) else { return }
    if summary.stoppedEarly, let why = summary.firstError { toasts.show(why, .warn) }
    else if summary.failed > 0 { toasts.show("Checked \(summary.checked) apps. \(summary.failed) couldn't be checked: \(summary.firstError ?? "")", .warn) }
    else { toasts.show(summary.checked == 1 ? "Checked 1 app" : "Checked \(summary.checked) apps", .success) }
}

/// Syncs with the person's other devices if that is turned on, and says if it didn't work. (With syncing off, nothing happens.)
@MainActor
func syncNow(_ model: LibraryModel, _ toasts: Toasts, quiet: Bool = false) async {
    await model.sync()
    switch model.syncState {
    case .idle: if !quiet { toasts.show("Your library is up to date on all your devices", .success) }
    case .failed(let message), .keychainBlocked(let message): toasts.show(message, .error)
    case .needsToken: toasts.show("Syncing needs your GitHub token. Add it in Settings.", .warn)
    case .needsPassphrase: toasts.show("Your synced library is locked. Enter its passphrase in Settings.", .warn)
    case .off, .syncing: break
    }
}
