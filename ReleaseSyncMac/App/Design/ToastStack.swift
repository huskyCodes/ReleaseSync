import SwiftUI

struct ToastStack: View {
    @Environment(Toasts.self) private var toasts

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(toasts.items) { toast in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: symbol(toast.kind)).foregroundStyle(tint(toast.kind)).font(.system(size: 14))
                    Text(toast.message).font(.system(size: 13)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                    Button { toasts.dismiss(toast) } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.faint) }
                        .buttonStyle(.plain).help("Close").accessibilityLabel("Close")
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .frame(minWidth: 260, maxWidth: 420, alignment: .leading)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
                .shadow(color: .black.opacity(0.3), radius: 14, y: 4)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .animation(Theme.motion(.easeOut(duration: 0.2)), value: toasts.items)
        .allowsHitTesting(!toasts.items.isEmpty)
    }

    private func symbol(_ k: Toasts.Toast.Kind) -> String {
        switch k { case .info: "info.circle.fill"; case .success: "checkmark.circle.fill"; case .warn: "exclamationmark.triangle.fill"; case .error: "xmark.octagon.fill" }
    }
    private func tint(_ k: Toasts.Toast.Kind) -> Color {
        switch k { case .info: Theme.accentText; case .success: Theme.success; case .warn: Theme.warn; case .error: Theme.danger }
    }
}
