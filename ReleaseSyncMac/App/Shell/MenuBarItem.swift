import AppKit
import ReleaseSyncKit

/// ReleaseSync in the menu bar: two circling arrows, how many updates are waiting, and a short menu (the Windows tray icon).
@MainActor
final class MenuBarItem: NSObject, NSMenuDelegate {
    struct Actions {
        var open: () -> Void, check: () -> Void, stopChecking: () -> Void, updateAll: () -> Void, settings: () -> Void
    }

    private let models: AppModels
    private let actions: Actions
    private var item: NSStatusItem?

    init(models: AppModels, actions: Actions) { self.models = models; self.actions = actions }

    /// Shows or hides it, with the number of updates beside it.
    func show(_ visible: Bool, updates: Int) {
        guard visible else { if let item { NSStatusBar.system.removeStatusItem(item) }; item = nil; return }
        if item == nil {
            let made = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            let menu = NSMenu(); menu.delegate = self; menu.autoenablesItems = false
            made.menu = menu
            made.button?.image = Self.icon
            made.button?.imagePosition = .imageLeading
            item = made
        }
        item?.button?.title = updates > 0 ? " \(updates)" : ""
        item?.button?.setAccessibilityLabel(updates > 0 ? "ReleaseSync, \(updates) update\(updates == 1 ? "" : "s") available" : "ReleaseSync")
        item?.button?.toolTip = updates > 0 ? "ReleaseSync: \(updates) update\(updates == 1 ? "" : "s") available" : "ReleaseSync"
    }

    func menuNeedsUpdate(_ menu: NSMenu) { menu.items = makeItems() }

    /// Made fresh each time it opens, so it always says how things are now.
    func makeItems() -> [NSMenuItem] {
        let updates = models.scheduler.waiting.count, checking = models.library.isChecking
        func entry(_ title: String, _ key: String = "", enabled: Bool = true, _ run: @escaping () -> Void) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: #selector(pressed(_:)), keyEquivalent: key)
            i.target = self; i.representedObject = run; i.isEnabled = enabled
            return i
        }
        func line(_ title: String) -> NSMenuItem { let i = NSMenuItem(title: title, action: nil, keyEquivalent: ""); i.isEnabled = false; return i }
        var items = [entry("Open ReleaseSync") { [actions] in actions.open() }, .separator(), line(updates == 0 ? "No updates waiting" : "\(updates) update\(updates == 1 ? "" : "s") available"), line(models.scheduler.lastCheckText)]
        items.append(checking ? entry("Stop checking") { [actions] in actions.stopChecking() } : entry("Check for updates", enabled: !models.library.isBusy) { [actions] in actions.check() })
        if updates > 0 { items.append(entry("Update all (\(updates))", enabled: !models.scheduler.isUpdatingAll) { [actions] in actions.updateAll() }) }
        items += [.separator(), entry("Settings…", ",") { [actions] in actions.settings() }, .separator()]
        items.append(entry("Quit ReleaseSync", "q") { NSApp.terminate(nil) })
        return items
    }

    @objc private func pressed(_ sender: NSMenuItem) { (sender.representedObject as? () -> Void)?() }

    /// Two arrows going round, drawn here. A template image, so macOS colours it for the menu bar.
    static let icon: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let c = NSPoint(x: 9, y: 9), r: CGFloat = 5.6
            NSColor.black.set()
            for start in [20.0, 200.0] {
                let end = start + 125, arc = NSBezierPath()
                arc.appendArc(withCenter: c, radius: r, startAngle: start, endAngle: end)
                arc.lineWidth = 1.7; arc.lineCapStyle = .round; arc.stroke()
                // the head: a small triangle at the end of the arc, pointing along it
                let a = end * .pi / 180, tip = a + 0.62
                func at(_ angle: Double, _ radius: CGFloat) -> NSPoint { NSPoint(x: c.x + cos(angle) * radius, y: c.y + sin(angle) * radius) }
                let head = NSBezierPath()
                head.move(to: at(tip, r)); head.line(to: at(a - 0.05, r + 2.7)); head.line(to: at(a - 0.05, r - 2.7)); head.close()
                head.fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "ReleaseSync"
        return image
    }()
}
