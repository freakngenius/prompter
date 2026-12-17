import Foundation

/// Fixed-speed scrolling. The percentage is a reading pace, not a pixel rate, so the
/// same setting feels the same at any font size.
public enum ScrollSpeed {
    public static let range = 5...100
    public static let step = 5
    public static let defaultPercent = 45

    /// Characters per second read at `percent`. 45 % is about 14 characters a second,
    /// which is roughly 150 words a minute.
    public static func charactersPerSecond(percent: Int) -> Double {
        Double(clamp(percent)) * 0.32
    }

    /// Approximate words per minute, for display.
    public static func wordsPerMinute(percent: Int) -> Int {
        Int((charactersPerSecond(percent: percent) * 60 / 5.8).rounded())
    }

    /// Points per second the text has to move so `charactersPerSecond` pass the reading line.
    /// `averageCharacterWidth` includes spaces (measure a sentence in the real font).
    public static func pointsPerSecond(percent: Int, lineHeight: Double, textWidth: Double, averageCharacterWidth: Double) -> Double {
        guard lineHeight > 0, textWidth > 0, averageCharacterWidth > 0 else { return 0 }
        let charactersPerLine = max(8, textWidth / averageCharacterWidth)
        return charactersPerSecond(percent: percent) / charactersPerLine * lineHeight
    }

    public static func clamp(_ percent: Int) -> Int {
        min(range.upperBound, max(range.lowerBound, percent))
    }

    /// One press of + or −, snapped to the step grid.
    public static func stepped(_ percent: Int, by direction: Int) -> Int {
        let snapped = (percent / step) * step
        let next = direction > 0 ? snapped + step : (snapped == percent ? percent - step : snapped)
        return clamp(next)
    }
}

public enum TimeFormat {
    /// "00:01:07" for the recording timer.
    public static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        return String(format: "%02d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
    }

    /// "54s", "5m23s", "1h05m".
    public static func short(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded()))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return String(format: "%dm%02ds", s / 60, s % 60) }
        return String(format: "%dh%02dm", s / 3600, (s / 60) % 60)
    }
}

public enum ReadingEstimate {
    /// Seconds to read `words` aloud at `wordsPerMinute`.
    public static func seconds(words: Int, wordsPerMinute: Double = 150) -> TimeInterval {
        guard wordsPerMinute > 0 else { return 0 }
        return Double(max(0, words)) / wordsPerMinute * 60
    }
}

public enum LevelMeter {
    /// Maps an average power level in dBFS to 0…1 for the meter. Quiet rooms sit near
    /// -60 dB, normal speech close to the phone around -25 to -10 dB.
    public static func normalized(decibels: Float) -> Float {
        guard decibels.isFinite else { return 0 }
        let floor: Float = -55, ceiling: Float = -8
        return min(1, max(0, (decibels - floor) / (ceiling - floor)))
    }

    /// Fast attack, slower release, so the bars jump with speech and settle smoothly.
    public static func smoothed(previous: Float, target: Float) -> Float {
        let k: Float = target > previous ? 0.6 : 0.2
        return previous + (target - previous) * k
    }
}

public enum ScriptVocabulary {
    /// Rare words first: names and jargon are what the recogniser most needs to hear about.
    public static func contextualStrings(_ tokens: [Token], limit: Int = 100) -> [String] {
        var counts: [String: Int] = [:]
        var originals: [String: String] = [:]
        for t in tokens where t.text.count > 2 && !t.isContinuation {
            counts[t.text, default: 0] += 1
            originals[t.text] = t.original
        }
        return counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value < $1.value }
            .prefix(limit)
            .compactMap { originals[$0.key] }
    }

    /// Index of the first token that starts at or after `utf16Offset` (tokens.count if none).
    public static func firstToken(atOrAfter utf16Offset: Int, in tokens: [Token]) -> Int {
        var lo = 0, hi = tokens.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if tokens[mid].utf16Range.lowerBound < utf16Offset { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}

public enum SampleScript {
    public static let text = """
    Welcome to Prompter. Tap the pencil button at the top right to paste or import your script.

    Speech recognition mode follows your voice: read out loud and the text moves with you. Words you have already said fade out so you never lose your place.

    Fixed speed mode scrolls at a steady pace. Use the minus and plus buttons to set it.

    Turn on the camera with the button at the bottom right, press record, and wait for three, two, one. When you stop, you can watch the take and save it to Photos with one tap.
    """
}

/// Exact scroll position for fixed-speed mode. UIScrollView rounds contentOffset to device
/// pixels, so adding a small per-frame step to the value read back can round to nothing
/// (or snap every speed to the same few rates). Keep the exact value here instead.
public struct ScrollAccumulator {
    public private(set) var exact: Double?

    public init() {}

    /// Next offset to set. `actual` is what the scroll view reports now; if it differs from
    /// the exact value by more than a pixel, something else moved it (drag, jump, relayout).
    public mutating func next(actual: Double, step: Double, limit: Double, pixel: Double) -> Double {
        var base = exact ?? actual
        if abs(base - actual) > pixel { base = actual }
        let value = min(limit, base + step)
        exact = value
        return value
    }

    public mutating func reset() { exact = nil }
}
