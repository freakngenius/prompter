import Foundation

/// Where speech mode puts the reading line for each word of the script.
public enum ReadingPath {
    /// Words on each side that a word's place is averaged over (see `offset`).
    public static let spread = 6

    /// The offset that puts the reading line at token `next`, the next word to read.
    ///
    /// Line by line, the line holding the word sits on the reading line as its first word
    /// comes up, and the text rises through the line as its words are read. That alone rushes
    /// the short last line of a paragraph, which also has to carry the blank line after it, so
    /// each place is averaged over the words around it with a triangular weight: the text eases
    /// into a paragraph break over a few words instead of lurching across it.
    /// `lineStarts` holds the first token of every line that has a word, `lineTops` its top.
    public static func offset(
        forToken next: Int, lineStarts: [Int], lineTops: [Double], tokenCount: Int, lineHeight: Double
    ) -> Double {
        guard let first = lineTops.first, let last = lineTops.last, lineStarts.count == lineTops.count,
              tokenCount > 0 else { return 0 }
        guard next < tokenCount else { return last }
        var total = 0.0
        var weights = 0.0
        for j in -spread...spread {
            let weight = Double(spread + 1 - abs(j))
            total += weight * lineByLine(next + j, lineStarts, lineTops, tokenCount, lineHeight)
            weights += weight
        }
        return max(first, min(last, total / weights))
    }

    /// The place before averaging: straight through each line by word count.
    static func lineByLine(_ token: Int, _ starts: [Int], _ tops: [Double], _ count: Int, _ lineHeight: Double) -> Double {
        let last = tops[tops.count - 1]
        guard token < count else { return last }
        if token < starts[0] {
            // Before the first word, carry on at the first line's pace: a wall of equal places
            // there would pull the first words' average ahead and launch the start.
            let end = starts.count > 1 ? starts[1] : count
            let nextTop = tops.count > 1 ? tops[1] : tops[0] + lineHeight
            return tops[0] + Double(token - starts[0]) * (nextTop - tops[0]) / Double(max(1, end - starts[0]))
        }
        let k = token
        var lo = 0
        var hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= k { lo = mid } else { hi = mid - 1 }
        }
        let end = lo + 1 < starts.count ? starts[lo + 1] : count
        let nextTop = lo + 1 < tops.count ? tops[lo + 1] : tops[lo] + lineHeight
        let fraction = Double(k - starts[lo]) / Double(max(1, end - starts[lo]))
        return min(last, tops[lo] + fraction * (nextTop - tops[lo]))
    }
}
