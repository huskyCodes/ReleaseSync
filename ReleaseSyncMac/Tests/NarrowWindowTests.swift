import ReleaseSyncKit
import SwiftUI
import XCTest
@testable import ReleaseSync

/// In the smallest window nothing may need more room than there is: the page would run out of the window, and take the search bar with it.
@MainActor
final class NarrowWindowTests: XCTestCase {
    private static let room: CGFloat = 568

    private func check<V: View>(_ name: String, _ models: AppModels, _ view: V, line: UInt = #line) {
        let host = NSHostingController(rootView: view.models(models))
        let wide = host.sizeThatFits(in: CGSize(width: Self.room, height: 800)).width
        XCTAssertLessThanOrEqual(wide, Self.room + 0.5, "\(name) doesn't fit", line: line)
    }

    func testEveryPageFits() {
        for page in Page.allCases { let m = AppModels.demo(); check(page.rawValue, m, PageHost(page: page)) }
        for page in Page.allCases { let m = AppModels.blank(); check("empty " + page.rawValue, m, PageHost(page: page)) }
    }

    func testDiscoverFitsWhateverItSays() {
        for hasToken in [true, false] { for mode in DiscoverMode.allCases {
            let m = AppModels.demo(); m.prefs.discoverMode = mode; m.prefs.discoverMacOnly = true
            m.discover.show(demo: .browse, items: DemoLibrary.discover(), status: "36 shown  ·  updated 1 second ago  ·  movement arrows appear on your next visit: today's ranking is saved now", hasToken: hasToken)
            check("\(mode)", m, DiscoverPage())
        } }
    }
}
