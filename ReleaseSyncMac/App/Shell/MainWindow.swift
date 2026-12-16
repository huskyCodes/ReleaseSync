import AppKit
import SwiftUI

/// ReleaseSync's one window. It is kept when it is closed and shown again, so there can never be two.
final class MainWindow: NSWindow {
    static let frameName = "ReleaseSync"
    /// The smallest layout the pages are made for, before the interface size is applied.
    static let smallest = NSSize(width: 820, height: 520)

    private var scale: CGFloat = 1

    init(models: AppModels, notifier: Notifier) {
        super.init(contentRect: NSRect(origin: .zero, size: NSSize(width: 1280, height: 820)), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        title = "ReleaseSync"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isReleasedWhenClosed = false
        isRestorable = false
        tabbingMode = .disallowed
        collectionBehavior.insert(.fullScreenPrimary)
        let host = NSHostingView(rootView: ScaledRoot().models(models).environment(notifier))
        host.sizingOptions = []          // the window decides its size, not what happens to be on the page
        // inside a plain view: as the window's own content view it would go on to reset the smallest size
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 1280, height: 820))
        host.frame = holder.bounds; host.autoresizingMask = [.width, .height]
        holder.addSubview(host)
        contentView = holder
        if let room = NSScreen.main?.visibleFrame.size { setContentSize(NSSize(width: min(1280, room.width), height: min(820, room.height))) }
        center()
    }

    /// Goes back to where the person left it, and remembers where it goes from now on.
    func rememberPlace() { setFrameUsingName(Self.frameName); setFrameAutosaveName(Self.frameName) }

    /// The interface size. Everything is drawn bigger or smaller, and the smallest window grows along so nothing runs out of room.
    func setScale(_ new: CGFloat, room: NSSize? = NSScreen.main?.visibleFrame.size) {
        scale = new
        let limit = room ?? NSSize(width: 10_000, height: 10_000)
        contentMinSize = NSSize(width: min(Self.smallest.width * new, limit.width), height: min(Self.smallest.height * new, limit.height))
        let now = contentLayoutRect.size, full = contentView?.frame.size ?? now
        if full.width < contentMinSize.width || full.height < contentMinSize.height {
            let top = frame.maxY
            setContentSize(NSSize(width: max(full.width, contentMinSize.width), height: max(full.height, contentMinSize.height)))
            setFrameOrigin(NSPoint(x: frame.minX, y: top - frame.height))
        }
        func tell(_ v: NSView) { v.viewDidChangeBackingProperties(); v.subviews.forEach(tell) }
        if let contentView { tell(contentView) }
    }

    /// SwiftUI draws text at this many pixels per point and then enlarges it, so the number grows with the interface size to keep text sharp.
    override var backingScaleFactor: CGFloat { super.backingScaleFactor * max(1, scale) }
}

extension EnvironmentValues {
    /// The room the window's title bar (with the three buttons) takes at the top, in the interface's own points.
    @Entry var titleBarHeight: CGFloat = 0
}

/// The whole interface at the size chosen in Settings (the Windows app's layout scale).
struct ScaledRoot: View {
    @Environment(ViewPrefs.self) private var prefs

    var body: some View {
        let scale = prefs.interfaceScale
        GeometryReader { outer in
            let top = outer.safeAreaInsets.top, size = CGSize(width: outer.size.width, height: outer.size.height + top)
            RootView()
                .environment(\.titleBarHeight, top / scale)
                .frame(width: size.width / scale, height: size.height / scale)
                .scaleEffect(scale, anchor: .topLeading)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .ignoresSafeArea()
        }
    }
}
