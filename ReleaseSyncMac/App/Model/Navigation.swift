import Foundation

/// The pages of the app, in the same order and with the same names as the Windows sidebar.
enum Page: String, CaseIterable, Identifiable {
    case library, updates, discover, tryLater, scan, importExport, activity, settings
    var id: String { rawValue }

    static let primary: [Page] = [.library, .updates, .discover, .tryLater, .scan, .importExport, .activity]

    var title: String {
        switch self {
        case .library: "Library"
        case .updates: "Updates"
        case .discover: "Discover"
        case .tryLater: "Try later"
        case .scan: "Scan Mac"
        case .importExport: "Import & Export"
        case .activity: "Activity"
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .library: "books.vertical"
        case .updates: "arrow.triangle.2.circlepath"
        case .discover: "globe"
        case .tryLater: "bookmark"
        case .scan: "magnifyingglass"
        case .importExport: "arrow.up.arrow.down"
        case .activity: "clock.arrow.circlepath"
        case .settings: "gearshape"
        }
    }
}
