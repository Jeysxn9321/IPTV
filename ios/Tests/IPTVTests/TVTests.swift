import SwiftUI
import XCTest
@testable import IPTV

final class TVTests: XCTestCase {
    func testDigitsWaitForTheNextOneThenTune() {
        var entry = DigitEntry()
        XCTAssertEqual(entry.press(1, last: 220), 1.2)
        XCTAssertEqual(entry.press(0, last: 220), 1.2)
        XCTAssertEqual(entry.press(4, last: 220), 0.24)
        XCTAssertEqual(entry.digits, "104")
        XCTAssertEqual(entry.take(), 104)
        XCTAssertEqual(entry.digits, "")
        XCTAssertNil(entry.take())
    }

    func testAFullNumberStartsAgain() {
        var entry = DigitEntry()
        _ = entry.press(1, last: 22)
        _ = entry.press(2, last: 22)
        XCTAssertEqual(entry.press(3, last: 22), 1.2)
        XCTAssertEqual(entry.take(), 3)
        XCTAssertEqual(entry.press(7, last: 0), 0.24)
    }

    private func layout(_ w: CGFloat, _ h: CGFloat, top: CGFloat = 0, _ panel: TVPanel = .channels,
                        drawer: Bool = true, overlay: Bool = false, tabletop: Bool = false) -> TVLayout {
        TVLayout(size: CGSize(width: w, height: h), insets: EdgeInsets(top: top, leading: 0, bottom: 0, trailing: 0),
                 panel: panel, drawer: drawer, overlay: overlay, tabletop: tabletop)
    }

    func testPortraitKeepsTheWholePictureAboveThePanel() {
        let l = layout(400, 860, top: 60)
        XCTAssertEqual(l.kind, .portrait)
        XCTAssertEqual(l.picture, CGRect(x: 0, y: 60, width: 400, height: 225))
        XCTAssertEqual(l.panel, CGRect(x: 0, y: 285, width: 400, height: 575))
        XCTAssertFalse(l.isPreview)
    }

    func testLandscapeIsAllPictureUntilAPanelIsAsked() {
        let l = layout(860, 400)
        XCTAssertEqual(l.kind, .landscape)
        XCTAssertEqual(l.picture, CGRect(x: 0, y: 0, width: 860, height: 400))
        XCTAssertNil(l.panel)
        XCTAssertEqual(layout(860, 400, overlay: true).picture.width, 860)
        XCTAssertTrue(layout(860, 400, .guide, overlay: true).isPreview)
    }

    func testWideScreenPutsTheListBesideThePicture() {
        let open = layout(1060, 800)
        XCTAssertEqual(open.kind, .wide)
        XCTAssertEqual(open.picture.width, 660)
        XCTAssertEqual(open.panel?.minX, 660)
        XCTAssertFalse(open.isPreview)
        XCTAssertNil(layout(1060, 800, drawer: false).panel)
        let guide = layout(1060, 800, .guide)
        XCTAssertTrue(guide.isPreview)
        XCTAssertEqual(guide.picture.width / guide.picture.height, 16 / 9, accuracy: 0.001)
    }

    func testTabletopSplitsTheScreenInTwo() {
        let l = layout(800, 1000, tabletop: true)
        XCTAssertEqual(l.kind, .tabletop)
        XCTAssertEqual(l.picture.maxY, 500)
        XCTAssertEqual(l.panel?.minY, 500)
    }
}
