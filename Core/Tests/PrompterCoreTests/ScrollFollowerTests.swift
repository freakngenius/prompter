import XCTest
@testable import PrompterCore

final class ScrollFollowerTests: XCTestCase {
    let frame = 1.0 / 120

    /// Follows words arriving at `times` (each one moving the target `step` points) and
    /// returns the position on every frame up to `until`.
    func follow(times: [Double], step: Double = 10, until: Double, window: Double = 1.3) -> [Double] {
        var follower = ScrollFollower(window: window)
        var heard = 0
        var positions: [Double] = []
        var t = 0.0
        while t < until {
            while heard < times.count, times[heard] <= t {
                heard += 1
                follower.setTarget(Double(heard) * step, at: times[heard - 1])
            }
            positions.append(follower.position(at: t))
            t += frame
        }
        return positions
    }

    func speeds(_ positions: [Double]) -> [Double] {
        zip(positions, positions.dropFirst()).map { ($1 - $0) / frame }
    }

    /// A word every 0.4 s, like 150 words a minute.
    let evenWords = stride(from: 0.4, to: 12, by: 0.4).map { $0 }
    /// What the recogniser really does: bursts of one to three words at uneven gaps.
    let burstyWords: [Double] = {
        var times: [Double] = [], t = 0.5
        let gaps = [0.3, 0.9, 0.4, 1.0, 0.25, 0.7, 0.5, 0.95, 0.35, 0.6]
        let sizes = [1, 3, 1, 2, 1, 3, 2, 1, 2, 1]
        for i in 0..<20 {
            times += Array(repeating: t, count: sizes[i % sizes.count])
            t += gaps[i % gaps.count]
        }
        return times
    }()

    func testGlidesToTheTargetAndRestsOneWindowLater() {
        var follower = ScrollFollower(window: 1.3)
        follower.setTarget(70, at: 0)
        XCTAssertEqual(follower.position(at: 0), 0)
        XCTAssertEqual(follower.position(at: 0.65), 35, accuracy: 1e-9)
        XCTAssertFalse(follower.isResting)
        XCTAssertEqual(follower.position(at: 1.3), 70)
        XCTAssertTrue(follower.isResting)
        XCTAssertEqual(follower.position(at: 5), 70)
    }

    func testNeverMovesBackWhileTheReaderMovesOn() {
        for words in [evenWords, burstyWords] {
            let positions = follow(times: words, until: 16)
            for (a, b) in zip(positions, positions.dropFirst()) {
                XCTAssertGreaterThanOrEqual(b, a - 1e-9)
            }
        }
    }

    func testSpeedHasNoBreaks() {
        // A word lands as a gentle change of speed, never a jump: from one frame to the next
        // the speed changes by under 5% of the reading pace, even when words come in bursts.
        for words in [evenWords, burstyWords] {
            let v = speeds(follow(times: words, until: 12))
            let pace = 10 * Double(words.filter { $0 < 10 }.count) / 10
            let biggest = zip(v, v.dropFirst()).map { abs($1 - $0) }.max() ?? 0
            XCTAssertLessThan(biggest, 0.05 * pace)
        }
    }

    func testEvenWordsGiveASteadySpeed() {
        let v = Array(speeds(follow(times: evenWords, until: 12))[(3 * 120)..<(10 * 120)])
        let mean = v.reduce(0, +) / Double(v.count)
        XCTAssertEqual(mean, 25, accuracy: 0.5)
        XCTAssertGreaterThan(v.min() ?? 0, 0.85 * mean)
        XCTAssertLessThan(v.max() ?? 0, 1.15 * mean)
    }

    func testKeepsMovingWhileWordsKeepComing() {
        let v = speeds(follow(times: burstyWords, until: 10))
        let last = burstyWords.last ?? 0
        let speaking = v.enumerated().filter { Double($0.offset) * frame > 1 && Double($0.offset) * frame < last }
        XCTAssertTrue(speaking.allSatisfy { $0.element > 0 })
    }

    func testRestsExactlyOneWindowAfterTheLastWord() {
        var follower = ScrollFollower(window: 1.3)
        for (i, t) in [0.4, 0.8, 1.2, 1.6].enumerated() {
            follower.setTarget(Double(i + 1) * 10, at: t)
            _ = follower.position(at: t)
        }
        XCTAssertLessThan(follower.position(at: 2.8), 40)
        XCTAssertEqual(follower.position(at: 2.9), 40)
        XCTAssertTrue(follower.isResting)
    }

    func testResetStopsAGlideWhereSomethingElsePutTheText() {
        var follower = ScrollFollower(window: 1.3)
        follower.setTarget(100, at: 0)
        _ = follower.position(at: 0.5)
        follower.reset(to: 300)
        XCTAssertTrue(follower.isResting)
        XCTAssertEqual(follower.position(at: 0.6), 300)
        XCTAssertEqual(follower.position(at: 3), 300)
        // The next word glides on from there.
        follower.setTarget(320, at: 3)
        XCTAssertEqual(follower.position(at: 3.65), 310, accuracy: 1e-9)
        XCTAssertEqual(follower.position(at: 4.3), 320)
    }

    func testAMoveCanTakeItsOwnTime() {
        var follower = ScrollFollower(window: 1.3)
        follower.setTarget(40, at: 0, window: 2.6)
        XCTAssertEqual(follower.position(at: 1.3), 20, accuracy: 1e-9)
        follower.setTarget(50, at: 1.3)
        // The short move ends first; the follower rests when the long one does.
        XCTAssertEqual(follower.position(at: 2.6), 50)
        XCTAssertTrue(follower.isResting)
    }

    func testARestartGlidesBack() {
        var follower = ScrollFollower(position: 200, window: 1.3)
        follower.setTarget(120, at: 0)
        var last = 200.0
        for i in 1...160 {
            let y = follower.position(at: Double(i) * frame)
            XCTAssertLessThanOrEqual(y, last + 1e-9)
            last = y
        }
        XCTAssertEqual(last, 120)
    }
}
