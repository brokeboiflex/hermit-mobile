import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import HappyLayout
import XCTest

/// Settings › Devices as `SettingsLayout` lays it out on an iPhone 402
/// wide: the connected computer's card under its header, then a linked
/// one's with Wake and the line under it. The page's rows are the shapes
/// here: a head with its tile, a status at the end and two lines under the
/// name; a fact with one line under it; Wake with its tile.
final class DevicesPageLayoutTests: XCTestCase {
    /// A computer's head: tile, "Online" measured 50.2 wide, two lines of 16.
    private let head = SettingsLayout.RowSpec(hasIcon: true, valueWidth: 50.2, accessory: .none, subtitle: true, subtitleHeight: 32)
    /// Processor, Memory, Graphics: one line under the title.
    private let fact = SettingsLayout.RowSpec(hasIcon: false, accessory: .none, subtitle: true, subtitleHeight: 16)
    private let wake = SettingsLayout.RowSpec(hasIcon: true, accessory: .none)
    private let hair: CGFloat = 1 / 3

    private func page(linkedFooter: CGFloat? = 32, graphics: CGFloat = 16) -> SettingsLayout {
        let cards = SettingsLayout.RowSpec(hasIcon: false, accessory: .none, subtitle: true, subtitleHeight: graphics)
        return SettingsLayout(width: 402, nameHeight: 0, subtitleHeight: 0,
                              cards: [[head, fact, fact, fact], [head, fact, fact, cards, wake]],
                              footers: [nil, linkedFooter], headers: [16, 16], searching: true)
    }

    func testTheConnectedComputersCard() {
        let layout = page()
        let card = layout.cards[0]
        assertFrame(card.header, rect(32, 8, 338, 16))
        assertFrame(card.frame, rect(16, 32, 370, 262))
        XCTAssertNil(card.footer)
        XCTAssertEqual(card.rows.map(\.box.height), [76, 62, 62, 62])

        // The head: the tile in the middle of the row's height, the name
        // over its two lines, the status at the end beside them.
        let head = card.rows[0]
        assertFrame(head.icon, rect(16, 23, 30, 30))
        assertFrame(head.title, rect(62, 10, 233, 22))
        assertFrame(head.subtitle, rect(62, 32, 233, 32))
        assertFrame(head.value, rect(303, 27, 51, 22))
        assertFrame(head.separator, rect(62, 76 - hair, 308, hair))
        XCTAssertNil(head.chevron)

        // A fact: its name from the card's edge, its detail under it.
        let processor = card.rows[1]
        XCTAssertNil(processor.icon)
        assertFrame(processor.box, rect(0, 76, 370, 62))
        assertFrame(processor.title, rect(16, 86, 338, 22))
        assertFrame(processor.subtitle, rect(16, 108, 338, 18))
        assertFrame(processor.separator, rect(16, 138 - hair, 354, hair))
        XCTAssertNil(card.rows[3].separator, "nothing under a card's last row")
    }

    func testALinkedComputersCardWithWakeAndTheLineUnderIt() {
        let layout = page()
        let card = layout.cards[1]
        assertFrame(card.header, rect(32, 318, 338, 16))
        assertFrame(card.frame, rect(16, 342, 370, 314))
        XCTAssertEqual(card.rows.map(\.box.height), [76, 62, 62, 62, 52])
        let wake = card.rows[4]
        assertFrame(wake.box, rect(0, 262, 370, 52))
        assertFrame(wake.icon, rect(16, 273, 30, 30))
        assertFrame(wake.title, rect(62, 277, 292, 22))
        XCTAssertNil(wake.subtitle)
        XCTAssertNil(wake.separator)
        // What the wake is doing or did, two lines here.
        assertFrame(card.footer, rect(32, 664, 338, 32))
        XCTAssertEqual(layout.contentHeight, 728)
    }

    /// Two graphics cards are two lines: the row grows, and what is under it moves down.
    func testARowGrowsForEveryGraphicsCard() {
        let layout = page(linkedFooter: 16, graphics: 32)
        let card = layout.cards[1]
        XCTAssertEqual(card.rows.map(\.box.height), [76, 62, 62, 76, 52])
        assertFrame(card.rows[3].subtitle, rect(16, 232, 338, 32))
        assertFrame(card.rows[4].box, rect(0, 276, 370, 52))
        assertFrame(card.frame, rect(16, 342, 370, 328))
        assertFrame(card.footer, rect(32, 678, 338, 16))
        XCTAssertEqual(layout.contentHeight, 726)
    }
}
