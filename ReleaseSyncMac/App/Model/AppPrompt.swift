import Foundation

/// A question in a small window: yes or no, perhaps with a line to type on or a box to tick (the Windows app's `PromptVM`).
struct AppPrompt: Identifiable {
    let id = UUID()
    var title: String
    var message = ""
    var ok = "OK"
    var danger = false
    /// The hint in the text box. Without one there is no text box.
    var placeholder: String?
    var text = ""
    /// The words beside the tick box. Without them there is no tick box.
    var check: String?
    /// Does it. Returns what is wrong with what was typed, in plain words, and the window stays open; nil closes it.
    var onOK: @MainActor (_ text: String, _ ticked: Bool) -> String?
}
