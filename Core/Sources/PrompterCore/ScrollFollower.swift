import Foundation

/// Voice mode's scroll. Each move of the target (a word heard) is spread over `window` seconds
/// with a triangular weight, so the text glides at the speaking pace instead of stepping a
/// line at a time. The weights are never negative, so the text only moves back when the target
/// does; the speed has no breaks; and the text comes to rest exactly `window` seconds after
/// the last move, however the recogniser bunches its words.
public struct ScrollFollower {
    public let window: Double
    /// Where the text is heading: the last target set.
    public private(set) var target: Double
    /// Moves older than the window, folded in.
    private var settled: Double
    private var moves: [(time: Double, size: Double, window: Double)] = []

    public init(position: Double = 0, window: Double = 1.3) {
        self.window = max(0.01, window)
        target = position
        settled = position
    }

    /// Nothing in flight.
    public var isResting: Bool { moves.isEmpty }

    /// Puts the text at `position` with nothing in flight. Something else put it there (a
    /// drag, a manual move, a new layout), and it stays until the target moves again.
    public mutating func reset(to position: Double) {
        target = position
        settled = position
        moves.removeAll()
    }

    /// The reader moved on: glide from wherever the text is now to `value`, over `window`
    /// seconds if given, otherwise the follower's own.
    public mutating func setTarget(_ value: Double, at time: Double, window: Double? = nil) {
        guard value != target else { return }
        moves.append((time, value - target, max(0.01, window ?? self.window)))
        target = value
    }

    /// Where the text belongs at `time`. Times only run forward.
    public mutating func position(at time: Double) -> Double {
        moves.removeAll { move in
            // A nanosecond of slack: 2.9 - 1.6 is a hair under 1.3 in floating point.
            let done = time - move.time >= move.window - 1e-9
            if done { settled += move.size }
            return done
        }
        return moves.reduce(settled) { $0 + $1.size * Self.share(time - $1.time, of: $1.window) }
    }

    /// How much of a move has happened `elapsed` seconds in: the running total of a triangle
    /// over the window, so a move starts and ends at rest with an unbroken speed between.
    static func share(_ elapsed: Double, of window: Double) -> Double {
        if elapsed <= 0 { return 0 }
        if elapsed >= window { return 1 }
        let u = elapsed / window
        return u <= 0.5 ? 2 * u * u : 1 - 2 * (1 - u) * (1 - u)
    }
}
