import CoreGraphics
import HappyLayout
import XCTest

/// The share extension's send screen (`ShareLayout`): where it goes, the
/// message going with it, a card of the files, what happened, and a bar
/// while it goes, 16 apart under the navigation bar.
final class ShareLayoutTests: XCTestCase {
    private let pixel: CGFloat = 0.5

    func testWhereItSavesThenACardOfWhatItSaves() {
        let layout = ShareLayout(
            size: phone, safeArea: phoneUnderBar, destination: fixed(200, 20),
            rows: [(fixed(120, 22), fixed(60, 18)), (fixed(100, 22), fixed(50, 18))],
            message: nil, progress: false, hairline: pixel
        )
        assertFrame(layout.destination, rect(16, 119, 361, 20))
        assertFrame(layout.card, rect(16, 155, 361, 132))
        XCTAssertEqual(layout.rows.count, 2)
        assertFrame(layout.rows[0].name, rect(32, 167, 329, 22))
        assertFrame(layout.rows[0].detail, rect(32, 191, 329, 18))
        XCTAssertNil(layout.rows[0].separator, "no hairline over the first")
        assertFrame(layout.rows[1].separator, rect(32, 221, 329, 0.5))
        assertFrame(layout.rows[1].name, rect(32, 233, 329, 22))
        assertFrame(layout.rows[1].detail, rect(32, 257, 329, 18))
        XCTAssertNil(layout.message)
        XCTAssertNil(layout.progress)
        assertSize(layout.contentSize, CGSize(width: 393, height: 345))
    }

    func testSavingSaysSoUnderTheCardWithItsBar() {
        let layout = ShareLayout(
            size: phone, safeArea: phoneUnderBar, destination: fixed(200, 20),
            rows: [(fixed(120, 22), fixed(60, 18)), (fixed(100, 22), fixed(50, 18))],
            message: fixed(80, 20), progress: true, hairline: pixel
        )
        assertFrame(layout.message, rect(16, 303, 361, 20))
        assertFrame(layout.progress, rect(16, 335, 361, 4))
        assertSize(layout.contentSize, CGSize(width: 393, height: 397))
    }

    /// An iPhone not paired with a computer: its words alone, under the bar.
    func testWordsAloneStandUnderTheBar() {
        let layout = ShareLayout(size: phone, safeArea: phoneUnderBar, destination: nil, rows: [], message: fixed(300, 60), progress: false, hairline: pixel)
        XCTAssertNil(layout.destination)
        XCTAssertNil(layout.card)
        XCTAssertTrue(layout.rows.isEmpty)
        assertFrame(layout.message, rect(16, 119, 361, 60))
        assertSize(layout.contentSize, CGSize(width: 393, height: 237))
    }

    /// A long name wraps in the card; nothing is cut off.
    func testALongNameWraps() {
        let name = text(String(repeating: "a", count: 50), lineHeight: 22)
        let layout = ShareLayout(size: phone, safeArea: phoneUnderBar, destination: nil, rows: [(name, fixed(60, 18))], message: nil, progress: false, hairline: pixel)
        assertFrame(layout.card, rect(16, 119, 361, 88))
        assertFrame(layout.rows[0].name, rect(32, 131, 329, 44))
        assertFrame(layout.rows[0].detail, rect(32, 177, 329, 18))
    }

    /// Sideways, everything keeps off the camera's side.
    func testSidewaysItKeepsInsideTheSafeAreasSides() {
        let layout = ShareLayout(
            size: CGSize(width: 852, height: 393), safeArea: LayoutInsets(top: 32, left: 59, bottom: 21, right: 59),
            destination: fixed(200, 20), rows: [], message: nil, progress: true, hairline: pixel
        )
        assertFrame(layout.destination, rect(75, 48, 702, 20))
        assertFrame(layout.progress, rect(75, 80, 702, 4))
        assertSize(layout.contentSize, CGSize(width: 852, height: 129))
    }

    /// To a conversation: the message's field under where it goes, then
    /// the card of files under the field.
    func testTheMessageFieldStandsBetweenWhereItGoesAndTheCard() {
        let layout = ShareLayout(
            size: phone, safeArea: phoneUnderBar, destination: fixed(200, 20), field: fixed(361, 120), placeholder: fixed(120, 22),
            rows: [(fixed(120, 22), fixed(60, 18))], message: nil, progress: false, hairline: pixel
        )
        assertFrame(layout.destination, rect(16, 119, 361, 20))
        assertFrame(layout.field, rect(16, 155, 361, 120))
        assertFrame(layout.placeholder, rect(28, 167, 337, 22))
        assertFrame(layout.card, rect(16, 291, 361, 66))
        assertFrame(layout.rows[0].name, rect(32, 303, 329, 22))
        assertSize(layout.contentSize, CGSize(width: 393, height: 415))
    }

    /// An empty field is still a few lines tall; a long message stops
    /// growing and scrolls inside.
    func testTheFieldKeepsBetweenItsBounds() {
        let short = ShareLayout(size: phone, safeArea: phoneUnderBar, destination: nil, field: fixed(361, 36), rows: [], message: nil, progress: false, hairline: pixel)
        assertFrame(short.field, rect(16, 119, 361, 96))
        XCTAssertNil(short.card)
        XCTAssertNil(short.placeholder, "a field with words in it has none")
        assertSize(short.contentSize, CGSize(width: 393, height: 273))
        let long = ShareLayout(size: phone, safeArea: phoneUnderBar, destination: nil, field: fixed(361, 900), rows: [], message: nil, progress: false, hairline: pixel)
        assertFrame(long.field, rect(16, 119, 361, 200))
    }
}
