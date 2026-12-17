import XCTest
@testable import PrompterCore

final class TextBoxTests: XCTestCase {
    // iPad Pro 12.9-inch in landscape; 60 pt Open Sans is about 82 pt a line.
    let width = 1366.0, height = 1024.0, line = 82.0

    func testStandardIsTodaysLayout() {
        let box = TextBox.standard(screenWidth: width)
        XCTAssertEqual(box.left * width, 48, accuracy: 1e-9)
        XCTAssertEqual((1 - box.right) * width, 48, accuracy: 1e-9)
        XCTAssertEqual(box.top, 0)
        XCTAssertEqual(box.bottom, 1)
        XCTAssertEqual(box.line, 1.0 / 3.0)
    }

    func testReadsOnlyAWholeBoxInsideTheScreen() {
        let good: [String: Any] = ["left": 0.1, "top": 0.2, "right": 0.7, "bottom": 0.9, "line": 0.25]
        XCTAssertEqual(TextBox(json: good), TextBox(left: 0.1, top: 0.2, right: 0.7, bottom: 0.9, line: 0.25))
        XCTAssertNil(TextBox(json: nil), "settings from before the box read as the standard layout")
        XCTAssertNil(TextBox(json: "box"))
        XCTAssertNil(TextBox(json: good.filter { $0.key != "line" }))
        XCTAssertNil(TextBox(json: good.merging(["right": 1.2]) { $1 }), "off the screen")
        XCTAssertNil(TextBox(json: good.merging(["left": -0.01]) { $1 }), "off the screen")
        XCTAssertNil(TextBox(json: good.merging(["left": 0.7]) { $1 }), "no width")
        XCTAssertNil(TextBox(json: good.merging(["top": 0.95]) { $1 }), "upside down")
        XCTAssertNil(TextBox(json: good.merging(["line": true]) { $1 }), "a boolean is not a number")
        XCTAssertNil(TextBox(json: good.merging(["top": "0.2"]) { $1 }), "a string is not a number")
    }

    func testRoundTripsThroughJSON() {
        let box = TextBox(left: 0.125, top: 0.0625, right: 0.875, bottom: 0.5, line: 0.4)
        XCTAssertEqual(TextBox(json: box.json), box)
        // As UserDefaults hands a saved dictionary back: NSNumber values.
        let saved = box.json.mapValues { NSNumber(value: $0) } as [String: Any]
        XCTAssertEqual(TextBox(json: saved), box)
    }

    func testAGoodBoxIsLeftAlone() {
        let box = TextBox(left: 0.3, top: 0.1, right: 0.9, bottom: 0.6, line: 0.5)
        XCTAssertEqual(box.fitted(screenWidth: width, screenHeight: height, lineHeight: line), box)
    }

    func testANarrowBoxGrowsEvenlyAndStaysOnTheScreen() {
        func fit(_ l: Double, _ r: Double) -> TextBox {
            TextBox(left: l, top: 0, right: r, bottom: 1, line: 0.3).fitted(screenWidth: width, screenHeight: height, lineHeight: line)
        }
        let middle = fit(0.45, 0.55)
        XCTAssertEqual(middle.left, 0.4, accuracy: 1e-12)
        XCTAssertEqual(middle.right, 0.6, accuracy: 1e-12)
        let atLeft = fit(0, 0.1)
        XCTAssertEqual(atLeft.left, 0, accuracy: 1e-12)
        XCTAssertEqual(atLeft.right, 0.2, accuracy: 1e-12)
        let atRight = fit(0.95, 1)
        XCTAssertEqual(atRight.left, 0.8, accuracy: 1e-12)
        XCTAssertEqual(atRight.right, 1, accuracy: 1e-12)
    }

    func testAShortBoxGrowsToTwoLinesDownwardUnlessTheScreenEnds() {
        let twoLines = 2 * line / height
        let low = TextBox(left: 0.2, top: 0.5, right: 0.8, bottom: 0.55, line: 0)
            .fitted(screenWidth: width, screenHeight: height, lineHeight: line)
        XCTAssertEqual(low.top, 0.5)
        XCTAssertEqual(low.bottom, 0.5 + twoLines, accuracy: 1e-12)
        let atBottom = TextBox(left: 0.2, top: 0.95, right: 0.8, bottom: 0.99, line: 0)
            .fitted(screenWidth: width, screenHeight: height, lineHeight: line)
        XCTAssertEqual(atBottom.bottom, 1)
        XCTAssertEqual(atBottom.top, 1 - twoLines, accuracy: 1e-12)
    }

    func testTheLineBeingReadStaysInsideTheBox() {
        // 256 points tall: the reading line can sit at most one line above the bottom edge.
        let box = TextBox(left: 0.2, top: 0.5, right: 0.8, bottom: 0.75, line: 1)
        let fitted = box.fitted(screenWidth: width, screenHeight: height, lineHeight: line)
        XCTAssertEqual(fitted.line, (256 - line) / 256, accuracy: 1e-12)
        XCTAssertEqual((fitted.bottom - fitted.top) * height * (1 - fitted.line), line, accuracy: 1e-9)
        var middle = box
        middle.line = 0.5
        XCTAssertEqual(middle.fitted(screenWidth: width, screenHeight: height, lineHeight: line).line, 0.5)
    }

    func testAnUnknownScreenOnlyKeepsTheBoxOnIt() {
        let box = TextBox(left: 0.45, top: 0.5, right: 0.55, bottom: 0.52, line: 0.9)
        let fitted = box.fitted(screenWidth: 0, screenHeight: 0, lineHeight: 0)
        XCTAssertEqual(fitted.right - fitted.left, TextBox.minWidth, accuracy: 1e-12)
        XCTAssertEqual(fitted.top, 0.5)
        XCTAssertEqual(fitted.bottom, 0.52)
        XCTAssertEqual(fitted.line, 0.9)
    }
}
