import ReleaseSyncKit
import SwiftUI

struct TopBar: View {
    @Environment(LibraryModel.self) private var model
    @Environment(AddModel.self) private var add
    @Environment(Navigator.self) private var nav
    @Environment(UpdateScheduler.self) private var scheduler
    let sidebarHidden: Bool
    /// Not much room: the check button shows its icon only.
    let narrow: Bool
    let toggleSidebar: () -> Void
    @State private var text = ""
    @FocusState private var searching: Bool

    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var isRepo: Bool { RepoRef.parse(text) != nil }

    var body: some View {
        let waiting = scheduler.waiting.count
        HStack(spacing: 0) {
            if sidebarHidden { IconButton(symbol: "sidebar.left", help: "Show sidebar", action: toggleSidebar).padding(.trailing, 10) }
            searchBox
            Spacer(minLength: 14)
            checkButton
            if waiting > 0 {
                Button { Task { await scheduler.updateAll() } } label: {
                    HStack(spacing: 8) { Image(systemName: "arrow.down.to.line").font(.system(size: 13, weight: .medium)); Text("Update all (\(waiting))") }.fixedSize()
                }
                .buttonStyle(PrimaryButtonStyle(height: 44)).padding(.leading, 8).disabled(scheduler.isUpdatingAll)
            }
        }
        .padding(.horizontal, 28).padding(.top, 2).padding(.bottom, 6)
        .titleBarPadding()
    }

    /// The search-and-add box: a link or owner/repo shows the project; anything else searches GitHub.
    private var searchBox: some View {
        HStack(spacing: 0) {
            Image(systemName: "magnifyingglass").font(.system(size: 14)).foregroundStyle(Theme.faint).frame(width: 46)
            TextField("", text: $text, prompt: Text(narrow ? "Search GitHub or paste a link to add it…" : "Search GitHub, or paste a repository link to add it…").foregroundStyle(Theme.faint))
                .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(Theme.text)
                .focused($searching)
                .onSubmit(submit)
                .onExitCommand { if text.isEmpty { searching = false } else { text = "" } }
                .accessibilityLabel("Search GitHub, or paste a repository link to add it")
            Button(action: submit) {
                HStack(spacing: 8) { Image(systemName: isRepo ? "plus" : "magnifyingglass").font(.system(size: 12, weight: .semibold)); Text(isRepo ? "Add" : "Search") }.fixedSize()
            }
            .buttonStyle(PrimaryButtonStyle(height: 32)).padding(6).disabled(isEmpty)
        }
        .frame(height: 44)
        .background(Theme.input, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(searching ? Theme.accent : Theme.line, lineWidth: 1))
        .frame(maxWidth: 760)
        .contentShape(Rectangle())
        .onTapGesture { searching = true }
        .onChange(of: nav.searchRequests) { _, _ in searching = true }
    }

    private func submit() {
        guard !isEmpty else { return }
        let typed = text
        if isRepo { text = "" }          // words stay, so a search can be changed
        Task { await add.open(typed) }
    }

    /// Check for updates; while that runs it counts along, and pressing it stops.
    @ViewBuilder private var checkButton: some View {
        if model.isChecking {
            let p = model.checkProgress
            Button { Task { await model.cancelCheck() } } label: {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    if !narrow { Text(p.map { "Checking \($0.done)/\($0.total)" } ?? "Checking…").monospacedDigit() }
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.faint)
                }.fixedSize()
            }
            .buttonStyle(OutlineButtonStyle(height: 44)).help("Stop checking").accessibilityLabel("Stop checking")
        } else {
            Button { Task { await scheduler.checkNow() } } label: {
                HStack(spacing: 8) {
                    if model.isBusy { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .medium)) }
                    if !narrow { Text(model.isBusy ? "Syncing…" : "Check for updates") }
                }.fixedSize()
            }
            .buttonStyle(OutlineButtonStyle(height: 44)).disabled(model.isBusy)
            .help("Check all apps for updates (⌘R). \(scheduler.lastCheckText).").accessibilityLabel("Check for updates")
        }
    }
}

/// Other pages' Check button (the top bar uses `UpdateScheduler.checkNow`): brings the library up to date, then looks for new releases of its apps, and says how it went.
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
