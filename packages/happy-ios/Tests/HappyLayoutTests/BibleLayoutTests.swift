import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import HappyLayout
import XCTest

/// Settings › Bible on an iPhone 402 wide under a 116-point bar: its own
/// page as `SettingsLayout` lays its rows out, a new note, and a file that
/// is gone.
final class BibleLayoutTests: XCTestCase {
    private let size = CGSize(width: 402, height: 874)
    private let safe = LayoutInsets(top: 116, left: 0, bottom: 34, right: 0)
    private let hair: CGFloat = 1 / 3

    // MARK: The page

    /// The status: its tile, "Synced" over "Last synced · 5 minutes ago",
    /// files over 50 MB said under the card; then Files, a folder with a
    /// chevron and a file with its size.
    func testTheStatusCardOverTheFiles() {
        let status = SettingsLayout.RowSpec(hasIcon: true, accessory: .none, subtitle: true, subtitleHeight: 16)
        let folder = SettingsLayout.RowSpec(hasIcon: true, accessory: .chevron)
        let file = SettingsLayout.RowSpec(hasIcon: true, accessory: .chevron, subtitle: true, subtitleHeight: 16)
        let layout = SettingsLayout(width: 402, nameHeight: 0, subtitleHeight: 0,
                                    cards: [[status], [folder, folder, file]],
                                    footers: [32, nil], headers: [nil, 16], searching: true)
        let card = layout.cards[0]
        assertFrame(card.frame, rect(16, 8, 370, 62))
        assertFrame(card.rows[0].icon, rect(16, 16, 30, 30))
        assertFrame(card.rows[0].title, rect(62, 10, 292, 22))
        assertFrame(card.rows[0].subtitle, rect(62, 32, 292, 18))
        XCTAssertNil(card.rows[0].chevron)
        // Too large to sync: two lines under the card.
        assertFrame(card.footer, rect(32, 78, 338, 32))

        let files = layout.cards[1]
        assertFrame(files.header, rect(32, 134, 338, 16))
        assertFrame(files.frame, rect(16, 158, 370, 166))
        XCTAssertEqual(files.rows.map(\.box.height), [52, 52, 62])
        XCTAssertNotNil(files.rows[0].chevron)
        assertFrame(files.rows[0].separator, rect(62, 52 - hair, 308, hair))
        // The chevron, 8 wide, and its gap of 8 take 16 off the text.
        assertFrame(files.rows[2].subtitle, rect(62, 136, 276, 18))
        XCTAssertNil(files.rows[2].separator)
    }

    // MARK: A new note

    private func note(keyboardTop: CGFloat? = nil, safe: LayoutInsets? = nil) -> BibleNoteLayout {
        BibleNoteLayout(size: size, safeArea: safe ?? self.safe, note: .fixed(width: 300, height: 15.6),
                        placeholder: .fixed(width: 120.4, height: 20.3), hairline: hair, keyboardTop: keyboardTop)
    }

    func testANoteUnderTheBar() {
        let layout = note()
        assertFrame(layout.note, rect(16, 128, 370, 16))
        assertFrame(layout.title, rect(16, 152, 370, 44))
        assertFrame(layout.divider, rect(16, 196, 370, hair))
        assertFrame(layout.body, rect(0, 196 + hair, 402, 874 - 196 - hair))
        XCTAssertEqual(layout.text, LayoutInsets(top: 12, left: 16, bottom: 24, right: 16))
        XCTAssertEqual(layout.bottomInset, 34, "the home indicator, with the keyboard down")
        assertFrame(layout.placeholder, rect(16, 12, 121, 21))
    }

    /// The keyboard up: the text keeps clear of it, nothing else moves.
    func testTheTextKeepsClearOfTheKeyboard() {
        let down = note()
        let up = note(keyboardTop: 538)
        XCTAssertEqual(up.bottomInset, 336)
        XCTAssertEqual(up.body, down.body)
        XCTAssertEqual(up.title, down.title)
        // A keyboard at or past the foot is down.
        XCTAssertEqual(note(keyboardTop: 874).bottomInset, 34)
    }

    /// Held sideways: the words keep off the camera's side; the text view
    /// still runs edge to edge.
    func testSidewaysTheWordsKeepOffTheSides() {
        let layout = BibleNoteLayout(size: CGSize(width: 874, height: 402), safeArea: LayoutInsets(top: 52, left: 62, bottom: 21, right: 62),
                                     note: .fixed(width: 600, height: 15.6), placeholder: .fixed(width: 120.4, height: 20.3), hairline: hair, keyboardTop: nil)
        assertFrame(layout.note, rect(78, 64, 718, 16))
        assertFrame(layout.title, rect(78, 88, 718, 44))
        assertFrame(layout.body, rect(0, 132 + hair, 874, 402 - 132 - hair))
        XCTAssertEqual(layout.text, LayoutInsets(top: 12, left: 78, bottom: 24, right: 78))
        assertFrame(layout.placeholder, rect(78, 12, 121, 21))
    }

    // MARK: A file that is gone

    func testAGoneFilesWords() {
        let layout = BibleFileLayout(size: size, safeArea: safe, message: .fixed(width: 300, height: 19.2))
        assertFrame(layout.message, rect(16, 140, 370, 20))
        XCTAssertEqual(BibleFileLayout(size: size, safeArea: safe, message: nil).message.height, 0)
    }
}
