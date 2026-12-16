import AppKit
import SwiftUI

/// The look of ReleaseSync, taken from the Windows app's theme files (UI/Theme.Dark.xaml, UI/Theme.Light.xaml, App.xaml) so the two
/// feel like one product. Colours follow the Mac's light or dark appearance (or the choice in Settings).
enum Theme {
    /// What the person can change in Settings. Views that use a colour or a measurement from here are drawn again when it changes.
    static let look = Look()

    @Observable
    final class Look {
        struct Accent {
            let base: Color, hover: Color, soft: Color, softStrong: Color, text: Color, on: Color
            /// The shades the Windows ThemeManager makes from the chosen colour.
            init(_ rgb: UInt32) {
                base = Color(hex: rgb)
                hover = base.blended(with: .white, 0.15)
                soft = Color(light: Color(hex: rgb, alpha: 0x1F / 255), dark: Color(hex: rgb, alpha: 0x2E / 255))
                softStrong = Color(hex: rgb, alpha: 0x55 / 255)
                text = Color(light: base.blended(with: .black, 0.25), dark: base.blended(with: .white, 0.12))
                let light = (0.299 * Double((rgb >> 16) & 0xFF) + 0.587 * Double((rgb >> 8) & 0xFF) + 0.114 * Double(rgb & 0xFF)) / 255
                on = light > 0.62 ? Color(hex: 0x10141C) : .white
            }
        }
        private(set) var accent = Accent(0x6C8CFF)
        var compact = false
        var reduceMotion = false
        func setAccent(_ hex: String) { accent = Accent(Color.rgb(hex) ?? 0x6C8CFF) }
    }

    static var accent: Color { look.accent.base }
    static var accentHover: Color { look.accent.hover }
    static var accentSoft: Color { look.accent.soft }
    static var accentSoftStrong: Color { look.accent.softStrong }
    static var accentText: Color { look.accent.text }
    /// Text and symbols on top of the accent colour: white, or dark on the lighter accents.
    static var onAccent: Color { look.accent.on }

    /// The animation to use, or none when motion is reduced here or in the Mac's Accessibility settings.
    static func motion(_ animation: Animation) -> Animation? { look.reduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : animation }

    static let bg = Color(light: Color(hex: 0xF3F5F9), dark: Color(hex: 0x0E1116))
    static let surface = Color(light: Color(hex: 0xFFFFFF), dark: Color(hex: 0x141820))
    static let card = Color(light: Color(hex: 0xFFFFFF), dark: Color(hex: 0x1A1F28))
    static let cardHover = Color(light: Color(hex: 0xF6F8FC), dark: Color(hex: 0x212733))
    static let line = Color(light: Color(hex: 0xE1E6EE), dark: Color(hex: 0x272E3A))
    static let text = Color(light: Color(hex: 0x18202E), dark: Color(hex: 0xE9EDF3))
    static let dim = Color(light: Color(hex: 0x566174), dark: Color(hex: 0x9BA5B4))
    static let faint = Color(light: Color(hex: 0x8993A4), dark: Color(hex: 0x6A7485))
    static let input = Color(light: Color(hex: 0xF7F9FC), dark: Color(hex: 0x10141A))
    static let soft = Color(light: Color(hex: 0x000000, alpha: 0x0F / 255), dark: Color(hex: 0xFFFFFF, alpha: 0x15 / 255))
    static let softHover = Color(light: Color(hex: 0x000000, alpha: 0x1A / 255), dark: Color(hex: 0xFFFFFF, alpha: 0x24 / 255))
    static let scrim = Color(light: Color(hex: 0x101828, alpha: 0x80 / 255), dark: Color(hex: 0x000000, alpha: 0xA6 / 255))

    static let success = Color(light: Color(hex: 0x16A765), dark: Color(hex: 0x3DD68C))
    static let successSoft = Color(light: Color(hex: 0x16A765, alpha: 0x1F / 255), dark: Color(hex: 0x3DD68C, alpha: 0x24 / 255))
    static let warn = Color(light: Color(hex: 0xB7791F), dark: Color(hex: 0xF5B94A))
    static let warnSoft = Color(light: Color(hex: 0xD69E2E, alpha: 0x26 / 255), dark: Color(hex: 0xF5B94A, alpha: 0x26 / 255))
    static let danger = Color(light: Color(hex: 0xD64545), dark: Color(hex: 0xF57878))
    static let dangerSoft = Color(light: Color(hex: 0xD64545, alpha: 0x1F / 255), dark: Color(hex: 0xF57878, alpha: 0x26 / 255))

    /// The brand tile: the same blue-to-violet gradient as the Windows app.
    static let brand = LinearGradient(colors: [Color(hex: 0x6C8CFF), Color(hex: 0x8A5CF6)], startPoint: .topLeading, endPoint: .bottomTrailing)

    // measurements, from App.xaml, Styles.xaml and ThemeManager (Compact keeps everything, on less space)
    static let cardRadius: CGFloat = 14
    static let rowRadius: CGFloat = 12
    static var pagePadding: CGFloat { look.compact ? 24 : 32 }
    static var panelGap: CGFloat { look.compact ? 7 : 14 }
    static var avatar: CGFloat { look.compact ? 32 : 46 }
    static var rowAvatar: CGFloat { look.compact ? 28 : 40 }
    static var gridMin: CGFloat { look.compact ? 268 : 300 }
    static var wideMin: CGFloat { look.compact ? 330 : 380 }
    static var buttonHeight: CGFloat { look.compact ? 26 : 34 }

    /// The padding of an app's card or row: as given, or tightened to the Windows Compact values (18, 16 becomes 11, 8; 16, 12 becomes 10, 4).
    static func density(_ p: EdgeInsets) -> EdgeInsets {
        guard look.compact else { return p }
        return EdgeInsets(top: max(4, p.top - 8), leading: (p.leading * 0.62).rounded(), bottom: max(4, p.bottom - 8), trailing: (p.trailing * 0.62).rounded())
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }

    /// The number in "#6C8CFF".
    static func rgb(_ hex: String) -> UInt32? { hex.count == 7 && hex.hasPrefix("#") ? UInt32(hex.dropFirst(), radix: 16) : nil }

    /// One colour for the light appearance and another for the dark one.
    init(light: Color, dark: Color) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(dark) : NSColor(light)
        })
    }

    func blended(with other: Color, _ amount: Double) -> Color {
        let a = NSColor(self).usingColorSpace(.sRGB) ?? .gray, b = NSColor(other).usingColorSpace(.sRGB) ?? .gray
        return Color(.sRGB, red: a.redComponent + (b.redComponent - a.redComponent) * amount, green: a.greenComponent + (b.greenComponent - a.greenComponent) * amount,
                     blue: a.blueComponent + (b.blueComponent - a.blueComponent) * amount, opacity: a.alphaComponent)
    }
}

// MARK: text styles (Styles.xaml: H1 26, H2 18, H3 14, Dim 12.5, Faint 11.5, Label 11)

extension Font {
    static let h1 = Font.system(size: 26, weight: .semibold)
    static let h2 = Font.system(size: 18, weight: .semibold)
    static let h3 = Font.system(size: 14, weight: .semibold)
    static var cardTitle: Font { Font.system(size: Theme.look.compact ? 13 : 15, weight: .semibold) }
    static let dim = Font.system(size: 12.5)
    static let faint = Font.system(size: 11.5)
    static let label = Font.system(size: 11, weight: .semibold)
}
