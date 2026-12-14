import Foundation
import HappyLayout
import XCTest

final class ChatWallpaperLayoutTests: XCTestCase {
    func testTilesCoverBoundsFromTopLeft() {
        let layout = ChatWallpaperLayout(size: CGSize(width: 500, height: 1000))
        // 500 / 480 -> 2 columns; 1000 / 480 -> 3 rows.
        XCTAssertEqual(layout.tiles.count, 6)
        XCTAssertEqual(layout.tiles[0], CGRect(x: 0, y: 0, width: 480, height: 480))
        XCTAssertEqual(layout.tiles[1], CGRect(x: 480, y: 0, width: 480, height: 480))
        XCTAssertEqual(layout.tiles[2], CGRect(x: 0, y: 480, width: 480, height: 480))
        XCTAssertEqual(layout.tiles[5], CGRect(x: 480, y: 960, width: 480, height: 480))

        XCTAssertTrue(ChatWallpaperLayout(size: .zero).tiles.isEmpty)
        XCTAssertTrue(ChatWallpaperLayout(size: CGSize(width: 400, height: 800), tile: 0).tiles.isEmpty)
    }

    func testPickerLayoutPlacesThreeColumnsWithExactFrames() {
        let layout = ChatWallpaperPickerLayout(width: 393, count: 6)
        XCTAssertEqual(layout.choices.count, 6)
        let side = SettingsLayout.Metrics.side
        let gap = ChatWallpaperPickerLayout.Metrics.gap
        let expectedWidth = ((393 - side * 2 - gap * 2) / 3).rounded(.down)
        let expectedHeight = (expectedWidth * ChatWallpaperPickerLayout.Metrics.aspect).rounded()
        XCTAssertEqual(layout.choices[0].frame.minX, side)
        XCTAssertEqual(layout.choices[0].frame.minY, ChatWallpaperPickerLayout.Metrics.top)
        XCTAssertEqual(layout.choices[0].preview, CGRect(x: 0, y: 0, width: expectedWidth, height: expectedHeight))
        XCTAssertEqual(layout.choices[1].frame.minX, side + expectedWidth + gap)
        XCTAssertEqual(layout.choices[3].frame.minX, side)
        XCTAssertEqual(layout.choices[3].frame.minY, layout.choices[0].frame.maxY + ChatWallpaperPickerLayout.Metrics.rowGap)
        XCTAssertEqual(layout.contentHeight, layout.choices[5].frame.maxY + SettingsLayout.Metrics.bottom)
    }
}
