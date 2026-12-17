import Foundation

/// Glass mode's text area, set from the Mac canvas: edges as fractions of the screen as seen in
/// the glass (origin top left), and the reading line as a fraction of the box's height. Kept as
/// fractions so the flips carry the box with them and a turned iPad stretches it.
public struct TextBox: Equatable {
    public var left: Double
    public var top: Double
    public var right: Double
    public var bottom: Double
    /// Top of the line being read, as a share of the box's height down from its top edge.
    public var line: Double

    /// The narrowest box: a fifth of the screen.
    public static let minWidth = 0.2
    /// The shortest box, in lines of script.
    public static let minLines = 2.0
    /// Today's layout: the full screen, text 48 points in from each side, reading line a third down.
    public static let standardInset = 48.0
    public static let standardLine = 1.0 / 3.0

    public init(left: Double, top: Double, right: Double, bottom: Double, line: Double) {
        self.left = left
        self.top = top
        self.right = right
        self.bottom = bottom
        self.line = line
    }

    /// Where the standard layout puts the text, as a box, on a screen this wide.
    public static func standard(screenWidth: Double) -> TextBox {
        let inset = screenWidth > 0 ? min(0.4, standardInset / screenWidth) : 0
        return TextBox(left: inset, top: 0, right: 1 - inset, bottom: 1, line: standardLine)
    }

    /// A box from JSON (the Mac's `set`, or saved settings). Nil unless every value is a number
    /// from 0 to 1, with the left edge before the right and the top above the bottom.
    public init?(json: Any?) {
        guard let object = json as? [String: Any],
              let left = RemoteCommand.number(object["left"]),
              let top = RemoteCommand.number(object["top"]),
              let right = RemoteCommand.number(object["right"]),
              let bottom = RemoteCommand.number(object["bottom"]),
              let line = RemoteCommand.number(object["line"]),
              [left, top, right, bottom, line].allSatisfy({ (0...1).contains($0) }),
              left < right, top < bottom else { return nil }
        self.init(left: left, top: top, right: right, bottom: bottom, line: line)
    }

    public var json: [String: Double] {
        ["left": left, "top": top, "right": right, "bottom": bottom, "line": line]
    }

    /// The box as it can be laid out on a screen this size with lines this tall: at least a
    /// fifth of the width and two lines high, and the reading line high enough that the line
    /// being read fits inside. A box that is too small grows downward and evenly sideways,
    /// staying on the screen; a larger font later grows it the same way.
    public func fitted(screenWidth: Double, screenHeight: Double, lineHeight: Double) -> TextBox {
        func unit(_ v: Double) -> Double { v.isFinite ? min(1, max(0, v)) : 0 }
        var l = unit(min(left, right)), r = unit(max(left, right))
        var t = unit(min(top, bottom)), b = unit(max(top, bottom))
        if r - l < Self.minWidth {
            let middle = (l + r) / 2
            l = middle - Self.minWidth / 2
            r = middle + Self.minWidth / 2
            if l < 0 { r -= l; l = 0 }
            if r > 1 { l -= r - 1; r = 1 }
        }
        let known = screenHeight > 0 && lineHeight > 0
        let minHeight = known ? min(1, Self.minLines * lineHeight / screenHeight) : 0
        if b - t < minHeight {
            b = t + minHeight
            if b > 1 { t = max(0, 1 - minHeight); b = 1 }
        }
        var maxLine = 1.0
        if known {
            let height = (b - t) * screenHeight
            maxLine = height > lineHeight ? (height - lineHeight) / height : 0
        }
        return TextBox(left: l, top: t, right: r, bottom: b, line: min(maxLine, max(0, unit(line))))
    }
}

/// A box change from the Mac: a new box, or back to the standard layout.
public enum TextBoxChange: Equatable {
    case set(TextBox)
    case reset
}
