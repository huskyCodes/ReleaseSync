import ReleaseSyncKit
import SwiftUI

/// The button for something that takes away (Windows `DangerButton`).
struct DangerButtonStyle: ButtonStyle {
    var height: CGFloat = Theme.buttonHeight
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.danger)
            .padding(.horizontal, 14)
            .frame(minHeight: height)
            .background(Theme.dangerSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.5)
    }
}

/// A line to type on, with the look of the app's other boxes.
struct BoxedField: View {
    let hint: String
    @Binding var text: String

    var body: some View {
        TextField(hint, text: $text, prompt: Text(hint).foregroundStyle(Theme.faint)).textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(Theme.text)
            .padding(.horizontal, 12).frame(height: 36)
            .background(Theme.input, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }
}

/// One question in a small window (the Windows `PromptDialog`).
struct PromptDialog: View {
    let prompt: AppPrompt
    let close: () -> Void
    @State private var text: String
    @State private var ticked = false
    @State private var problem: String?
    @FocusState private var typing: Bool

    init(prompt: AppPrompt, close: @escaping () -> Void) { self.prompt = prompt; self.close = close; _text = State(initialValue: prompt.text) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(prompt.title).font(.system(size: 19, weight: .semibold)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
            if !prompt.message.isEmpty {
                Text(prompt.message).font(.system(size: 13)).foregroundStyle(Theme.dim).lineSpacing(2).fixedSize(horizontal: false, vertical: true).padding(.top, 10)
            }
            if let hint = prompt.placeholder {
                BoxedField(hint: hint, text: $text).focused($typing).onSubmit(confirm).onChange(of: text) { _, _ in problem = nil }.padding(.top, 18)
            }
            if let check = prompt.check { Toggle(check, isOn: $ticked).toggleStyle(.checkbox).font(.system(size: 13)).foregroundStyle(Theme.text).padding(.top, 18) }
            if let problem { Text(problem).font(.system(size: 13)).foregroundStyle(Theme.danger).fixedSize(horizontal: false, vertical: true).padding(.top, 10) }
            HStack(spacing: 10) {
                Spacer()
                Button("Cancel", action: close).buttonStyle(SoftButtonStyle()).keyboardShortcut(.cancelAction)
                if prompt.danger { Button(prompt.ok, action: confirm).buttonStyle(DangerButtonStyle()) }
                else { Button(prompt.ok, action: confirm).buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction) }
            }
            .padding(.top, 24)
        }
        .padding(EdgeInsets(top: 26, leading: 28, bottom: 22, trailing: 28))
        .frame(width: 440)
        .background(Theme.surface)
        .onAppear { typing = prompt.placeholder != nil }
    }

    private func confirm() {
        problem = prompt.onOK(text, ticked)
        if problem == nil { close() }
    }
}

/// Choosing another repository for an app: paste its address or search for it, see what was found, then switch.
struct RelinkDialog: View {
    @Environment(LibraryModel.self) private var library
    @Bindable var model: RelinkModel
    let close: () -> Void
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Change \(model.app.title)'s repository").font(.system(size: 19, weight: .semibold)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
            Text("It's currently linked to \(model.app.url?.absoluteString ?? model.app.fullName). Paste the address of the right project (GitHub, GitLab, Codeberg, or a self-hosted site), or type a name to search GitHub. ReleaseSync keeps your notes, group and installed version, and checks the new repository for updates.")
                .font(.system(size: 13)).foregroundStyle(Theme.dim).lineSpacing(2).fixedSize(horizontal: false, vertical: true).padding(.top, 10)
            HStack(spacing: 8) {
                BoxedField(hint: "https://github.com/owner/project", text: $model.text).focused($typing).onSubmit { Task { await model.submit() } }
                Button("Find") { Task { await model.submit() } }.buttonStyle(SoftButtonStyle()).disabled(model.isWorking || isBlankText(model.text))
            }
            .padding(.top, 18)
            if let problem = model.problem { Text(problem).font(.system(size: 13)).foregroundStyle(Theme.danger).fixedSize(horizontal: false, vertical: true).padding(.top, 10) }
            stage
            HStack(spacing: 10) {
                Spacer()
                Button("Cancel", action: close).buttonStyle(SoftButtonStyle()).keyboardShortcut(.cancelAction)
                if case .found = model.stage { Button("Switch") { Task { await model.confirm() } }.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction) }
            }
            .padding(.top, 24)
        }
        .padding(EdgeInsets(top: 26, leading: 28, bottom: 22, trailing: 28))
        .frame(width: 520)
        .background(Theme.surface)
        .onAppear { typing = true }
    }

    @ViewBuilder private var stage: some View {
        switch model.stage {
        case .asking: EmptyView()
        case .working(let words):
            HStack(spacing: 10) { ProgressView().controlSize(.small); Text(words).font(.dim).foregroundStyle(Theme.dim) }.padding(.top, 18)
        case .results(let found):
            Text("Pick the right project for \(model.app.title)").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).padding(.top, 18).padding(.bottom, 6)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(found, id: \.fullName) { repo in
                        HStack(spacing: 10) {
                            line(repo, lines: 1)
                            Button("Use this one") { model.choose(repo) }.buttonStyle(OutlineButtonStyle(height: 28))
                        }
                        .padding(.vertical, 8)
                        if repo.fullName != found.last?.fullName { Divider().overlay(Theme.line.opacity(0.6)) }
                    }
                }
            }
            .frame(height: min(CGFloat(found.count) * 56, 280))
        case .found(let repo):
            line(repo, lines: 3).card(padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)).padding(.top, 18)
        }
    }

    private func line(_ repo: RepoInfo, lines: Int) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Avatar(name: repo.name, size: 38, url: library.isDemo ? nil : repo.avatarUrl.flatMap(URL.init(string:)))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(repo.fullName).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    if repo.source != "github" { Pill(text: RepoLinks.sourceName(repo.source)) }
                    if repo.stars > 0 { Label(repo.stars.compact, systemImage: "star.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.dim).fixedSize() }
                }
                Text(isBlankText(repo.description) ? "No description." : repo.description!).font(.faint).foregroundStyle(Theme.dim).lineLimit(lines)
                if repo.archived { Text("This project is archived, so it won't get new releases.").font(.faint).foregroundStyle(Theme.warn) }
            }
            Spacer(minLength: 0)
        }
    }
}

/// Shows the questions that the app's menus and buttons ask.
private struct AppPrompts: ViewModifier {
    @Environment(AppActions.self) private var actions

    func body(content: Content) -> some View {
        @Bindable var actions = actions
        content
            .sheet(item: $actions.prompt) { p in PromptDialog(prompt: p) { actions.prompt = nil } }
            .background { Color.clear.sheet(item: $actions.relinking) { m in RelinkDialog(model: m) { actions.relinking = nil } } }
    }
}

extension View { func appPrompts() -> some View { modifier(AppPrompts()) } }
