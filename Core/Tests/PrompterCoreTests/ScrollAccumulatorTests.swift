import XCTest
@testable import PrompterCore

final class ScrollAccumulatorTests: XCTestCase {
    /// What UIScrollView does to contentOffset on a 3x screen.
    func rounded(_ y: Double) -> Double { (y * 3).rounded() / 3 }

    func testSmallStepsStillMoveOnAPixelRoundingScrollView() {
        var acc = ScrollAccumulator()
        var shown = 0.0
        for _ in 0..<60 {
            shown = rounded(acc.next(actual: shown, step: 0.15, limit: 1_000, pixel: 1.0 / 3))
        }
        // 60 frames × 0.15 pt = 9 pt, give or take a pixel.
        XCTAssertEqual(shown, 9, accuracy: 0.34)
    }

    func testDifferentSpeedsGiveDifferentDistances() {
        func distance(step: Double) -> Double {
            var acc = ScrollAccumulator()
            var shown = 0.0
            for _ in 0..<60 { shown = rounded(acc.next(actual: shown, step: step, limit: 1_000, pixel: 1.0 / 3)) }
            return shown
        }
        // Rates that the old read-back loop snapped to the same 20 pt/s.
        XCTAssertGreaterThan(distance(step: 0.30) - distance(step: 0.20), 5)
    }

    func testResyncsAfterSomethingElseMovesTheView() {
        var acc = ScrollAccumulator()
        _ = acc.next(actual: 0, step: 0.2, limit: 1_000, pixel: 1.0 / 3)
        // A drag or jump put the view at 300.
        let y = acc.next(actual: 300, step: 0.2, limit: 1_000, pixel: 1.0 / 3)
        XCTAssertEqual(y, 300.2, accuracy: 0.0001)
    }

    func testStopsAtTheLimit() {
        var acc = ScrollAccumulator()
        XCTAssertEqual(acc.next(actual: 99.9, step: 5, limit: 100, pixel: 1.0 / 3), 100)
        XCTAssertEqual(acc.next(actual: 100, step: 5, limit: 100, pixel: 1.0 / 3), 100)
    }
}
