import SwiftUI
import UIKit

/// The scrolling script. A UITextView on TextKit 1 because the engine needs the line of any
/// word, and a custom layout manager fades words already spoken without re-laying out text.
///
/// Geometry: the top text inset equals the reading line, so the content offset that puts a
/// line on the reading line is simply that line's top in text-container coordinates.
final class PrompterView: UIView, UITextViewDelegate, UIGestureRecognizerDelegate {
    var onUserScrollBegan: (() -> Void)?
    var onUserScrollEnded: (() -> Void)?
    var onTap: (() -> Void)?
    /// Two fingers, two taps (glass mode: leave it). A single tap still plays and pauses.
    var onTwoFingerDoubleTap: (() -> Void)?
    /// First time the view has a size: the engine puts its current line on the reading line.
    var onFirstLayout: (() -> Void)?
    /// Height at the top that belongs to the front camera (Dynamic Island) when the view starts
    /// at the screen's top edge. The reading line sits just below it.
    var cameraClearance: CGFloat = 0 {
        didSet { if cameraClearance != oldValue { geometryChanged() } }
    }
    /// Glass mode: the reading line sits at this share of the height instead.
    var readingLineFraction: CGFloat? {
        didSet { if readingLineFraction != oldValue { geometryChanged() } }
    }
    var horizontalInset: CGFloat = 20 {
        didSet { if horizontalInset != oldValue { geometryChanged() } }
    }
    /// Glass mode's text box from the Mac canvas, as fractions of this view as seen in the glass.
    /// Nil fills the view, with `horizontalInset` and `readingLineFraction` as before.
    var textBox: TextBox? {
        didSet { if textBox != oldValue { geometryChanged() } }
    }
    /// A beam-splitter glass shows the screen reversed; flipping the text puts it right again.
    var flip = Flip() {
        didSet { stage.transform = flip.transform }
    }

    private let layout = SpokenLayoutManager()
    private let textView: UITextView
    /// Holds the text and its edge fade so a flip turns both. SwiftUI sets this view's frame,
    /// and a frame is undefined under a transform, so the flip goes on this child instead.
    private let stage = UIView()
    private(set) var tokens: [Token] = []
    private var font = Fonts.prompter(size: 27)
    private var dimmedLength = 0
    private var lineCache: (starts: [Int], tops: [CGFloat])?
    /// When the last animated scroll (a manual move) should be over. UIKit says when it ends;
    /// the deadline covers an animation that another scroll cut short without saying so.
    private var scrollAnimationEnd: CFTimeInterval = 0
    private var laidOutSize = CGSize.zero
    /// Softens lines cut by the band's top and bottom edges.
    private let edgeFade = CAGradientLayer()
    private var fixedScroll = ScrollAccumulator()

    override init(frame: CGRect) {
        let storage = NSTextStorage()
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        textView = UITextView(frame: .zero, textContainer: container)
        super.init(frame: frame)
        textView.isEditable = false
        textView.isSelectable = false
        textView.backgroundColor = .clear
        textView.showsVerticalScrollIndicator = false
        textView.showsHorizontalScrollIndicator = false
        textView.contentInsetAdjustmentBehavior = .never
        textView.textContainer.lineFragmentPadding = 0
        textView.alwaysBounceVertical = true
        textView.scrollsToTop = false
        textView.delegate = self
        stage.addSubview(textView)
        addSubview(stage)

        edgeFade.colors = [UIColor.clear.cgColor, UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
        stage.layer.mask = edgeFade

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        addGestureRecognizer(tap)
        let twoFinger = UITapGestureRecognizer(target: self, action: #selector(twoFingerDoubleTapped))
        twoFinger.numberOfTouchesRequired = 2
        twoFinger.numberOfTapsRequired = 2
        twoFinger.cancelsTouchesInView = false
        addGestureRecognizer(twoFinger)
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laidOutSize else { return }
        // Keep the line on the reading line when the size changes (panel, rotation, first layout).
        let anchor = laidOutSize == .zero ? nil : tokenAtReadingLine()
        laidOutSize = bounds.size
        // A flip is a scale of -1, so the stage always matches this view's size.
        stage.bounds = CGRect(origin: .zero, size: bounds.size)
        stage.center = CGPoint(x: bounds.midX, y: bounds.midY)
        applyTextFrame()
        lineCache = nil
        if let anchor {
            scroll(toToken: anchor, animated: false)
        } else {
            onFirstLayout?()
        }
    }

    // MARK: - Content

    var lineHeight: CGFloat { font.lineHeight }
    var textWidth: CGFloat { max(1, textFrame.width - 2 * sideInset) }
    /// Where the top of the line being read sits in the text: right under the camera housing
    /// when there is one (portrait), otherwise just below the band's top edge. Glass mode sets a
    /// fraction, or its box carries one.
    var readingLineY: CGFloat {
        if let box = fittedBox { return (textFrame.height * CGFloat(box.line)).rounded() }
        if let readingLineFraction { return (bounds.height * readingLineFraction).rounded() }
        return cameraClearance > 24 ? (cameraClearance - 10).rounded() : 10
    }

    /// The box as it fits this view and font: two lines tall at least, the line read inside it.
    private var fittedBox: TextBox? {
        textBox?.fitted(screenWidth: Double(bounds.width), screenHeight: Double(bounds.height), lineHeight: Double(lineHeight))
    }

    /// Where the text sits in the stage: the box, on whole pixels, or the whole view.
    private var textFrame: CGRect {
        guard let box = fittedBox else { return stage.bounds }
        let p = pixel
        func snap(_ v: Double) -> CGFloat { (CGFloat(v) / p).rounded() * p }
        let x0 = snap(box.left * Double(bounds.width)), x1 = snap(box.right * Double(bounds.width))
        let y0 = snap(box.top * Double(bounds.height)), y1 = snap(box.bottom * Double(bounds.height))
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// A box's edges are the text's edges.
    private var sideInset: CGFloat { textBox == nil ? horizontalInset : 0 }

    /// Frame, edge fade and insets for the current size, box and font.
    private func applyTextFrame() {
        textView.frame = textFrame
        updateEdgeFade()
        updateInsets()
    }

    /// Reading line, insets, box or text width changed: re-wrap and keep the same line in place.
    private func geometryChanged() {
        guard laidOutSize != .zero else { return }
        let anchor = tokenAtReadingLine()
        applyTextFrame()
        lineCache = nil
        scroll(toToken: anchor, animated: false)
    }

    /// Lines above the reading line fade out toward the top; the bottom edge softens too.
    private func updateEdgeFade() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let frame = textFrame
        edgeFade.frame = frame
        let height = max(frame.height, 1)
        var top = min(0.45, max(12, readingLineY) / height)
        var bottom = max(top + 0.05, 1 - 28 / height)
        if textBox != nil {
            // A box can put the line being read against either edge; it never fades.
            top = min(0.45, readingLineY / height)
            bottom = min(1, max(bottom, (readingLineY + lineHeight) / height))
        }
        edgeFade.locations = [0, NSNumber(value: Double(top)), NSNumber(value: Double(bottom)), 1]
        CATransaction.commit()
    }

    func setContent(text: String, tokens: [Token], font: UIFont, alignment: NSTextAlignment) {
        self.tokens = tokens
        self.font = font
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byWordWrapping
        textView.attributedText = NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: UIColor.white,
            .paragraphStyle: paragraph,
        ])
        dimmedLength = 0
        layout.spokenCharacterCount = 0
        lineCache = nil
        applyTextFrame()
        // UITextView lays out new text in its next pass and then restores the scroll position it
        // recorded for the old text, clamped to the new length. Laying out now lets the caller's
        // scroll (top of a new script, or the kept line after a style change) come last.
        textView.layoutIfNeeded()
    }

    private func updateInsets() {
        let top = readingLineY
        let bottom = max(0, textFrame.height - top - lineHeight)
        let insets = UIEdgeInsets(top: top, left: sideInset, bottom: bottom, right: sideInset)
        if textView.textContainerInset != insets {
            textView.textContainerInset = insets
            lineCache = nil
        }
    }

    // MARK: - Lines

    /// First token of every visual line that holds a word, and that line's top.
    private var lines: (starts: [Int], tops: [CGFloat]) {
        if let lineCache { return lineCache }
        guard !tokens.isEmpty, bounds.width > 0 else { return ([], []) }
        layout.ensureLayout(for: textView.textContainer)
        var starts: [Int] = []
        var tops: [CGFloat] = []
        var lastTop = -CGFloat.infinity
        for (i, token) in tokens.enumerated() where !token.isContinuation {
            let glyph = layout.glyphIndexForCharacter(at: token.utf16Range.lowerBound)
            let top = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
            if top > lastTop + 0.5 {
                starts.append(i)
                tops.append(top)
                lastTop = top
            }
        }
        lineCache = (starts, tops)
        return (starts, tops)
    }

    var lineCount: Int { lines.starts.count }

    func lineIndex(ofToken i: Int) -> Int {
        let starts = lines.starts
        guard !starts.isEmpty else { return 0 }
        var lo = 0, hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= i { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    /// The largest offset: last line on the reading line.
    var maxOffset: CGFloat { lines.tops.last ?? 0 }

    var pixel: CGFloat { 1 / max(1, traitCollection.displayScale) }

    /// Speech mode's target for token `next`, the next word to read: every word moves the text
    /// a little instead of every line moving it a lot (see `ReadingPath`).
    func followOffset(forToken next: Int) -> CGFloat {
        let (starts, tops) = lines
        return CGFloat(ReadingPath.offset(
            forToken: next,
            lineStarts: starts,
            lineTops: tops.map(Double.init),
            tokenCount: tokens.count,
            lineHeight: Double(lineHeight)
        ))
    }

    func offset(forToken i: Int) -> CGFloat {
        let tops = lines.tops
        guard !tops.isEmpty else { return 0 }
        return tops[lineIndex(ofToken: i)]
    }

    func tokenAtReadingLine() -> Int { token(atOffset: textView.contentOffset.y) }

    /// First token of the line sitting on the reading line at `offset`.
    func token(atOffset offset: CGFloat) -> Int {
        let (starts, tops) = lines
        guard !starts.isEmpty else { return 0 }
        let y = offset + lineHeight / 2
        var lo = 0, hi = tops.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if tops[mid] <= y { lo = mid } else { hi = mid - 1 }
        }
        return starts[lo]
    }

    /// First token of the line `delta` lines away from token `i`'s line.
    func token(movingLines delta: Int, from i: Int) -> Int {
        let starts = lines.starts
        guard !starts.isEmpty else { return 0 }
        let target = min(starts.count - 1, max(0, lineIndex(ofToken: i) + delta))
        return starts[target]
    }

    // MARK: - Scrolling

    var isUserInteracting: Bool { textView.isTracking || textView.isDragging || textView.isDecelerating }
    var isAtEnd: Bool { textView.contentOffset.y >= maxOffset - 1 }
    /// Where the text is now (pixel-rounded by the scroll view) and the exact value the fixed
    /// scroll aims for, for the frame trace.
    var shownOffset: Double { Double(textView.contentOffset.y) }
    var exactOffset: Double? { fixedScroll.exact }

    func scroll(toToken i: Int, animated: Bool) {
        let y = min(maxOffset, offset(forToken: i))
        guard abs(textView.contentOffset.y - y) > 0.5 else { return }
        scrollAnimationEnd = animated ? CACurrentMediaTime() + 0.6 : 0
        textView.setContentOffset(CGPoint(x: 0, y: y), animated: animated)
    }

    /// A manual move is still animating; speech's glide waits for it.
    var isAnimatingScroll: Bool { CACurrentMediaTime() < scrollAnimationEnd }

    /// Speech mode's glide, one frame: puts the reading line at `y`.
    func follow(to y: CGFloat) {
        textView.contentOffset = CGPoint(x: 0, y: min(maxOffset, y))
    }

    /// Fixed-speed step. Returns false once the last line reaches the reading line.
    @discardableResult
    func advance(by points: CGFloat) -> Bool {
        let limit = maxOffset
        let y = CGFloat(fixedScroll.next(
            actual: Double(textView.contentOffset.y),
            step: Double(points),
            limit: Double(limit),
            pixel: Double(pixel)
        ))
        textView.contentOffset = CGPoint(x: 0, y: y)
        return y < limit - 0.5
    }

    // MARK: - Spoken words

    /// Fades every word before token `n` (the next word to be read).
    func setSpoken(upToToken n: Int) {
        let length = textView.textStorage.length
        let target: Int
        if n <= 0 || tokens.isEmpty {
            target = 0
        } else if n >= tokens.count {
            target = length
        } else {
            target = min(length, tokens[n].utf16Range.lowerBound)
        }
        guard target != dimmedLength else { return }
        let changed = NSRange(location: min(target, dimmedLength), length: abs(target - dimmedLength))
        layout.spokenCharacterCount = target
        dimmedLength = target
        layout.invalidateDisplay(forCharacterRange: changed)
    }

    // MARK: - Position (Mac remote)

    /// The visual line on the reading line, in UTF-16 offsets of the script (the text shown is
    /// the script exactly, so the Mac can mark the same characters).
    func readingLineCharacterRange() -> NSRange? {
        guard !tokens.isEmpty, laidOutSize != .zero else { return nil }
        let first = tokens[min(tokens.count - 1, tokenAtReadingLine())]
        layout.ensureLayout(for: textView.textContainer)
        let glyph = layout.glyphIndexForCharacter(at: first.utf16Range.lowerBound)
        var glyphs = NSRange()
        layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &glyphs)
        return layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    }

    /// Characters drawn faded because they were spoken.
    var spokenCharacterCount: Int { dimmedLength }

    // MARK: - UIScrollViewDelegate

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        onUserScrollBegan?()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { onUserScrollEnded?() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        onUserScrollEnded?()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        scrollAnimationEnd = 0
    }

    @objc private func tapped() {
        onTap?()
    }

    @objc private func twoFingerDoubleTapped() {
        onTwoFingerDoubleTap?()
    }

    /// The tap that stops a coasting scroll is not a play/pause tap.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !textView.isDecelerating
    }
}

/// Mirror settings for a beam-splitter rig. Both together turn the text 180 degrees.
struct Flip: Equatable {
    var horizontal = false
    var vertical = false

    var transform: CGAffineTransform {
        CGAffineTransform(scaleX: horizontal ? -1 : 1, y: vertical ? -1 : 1)
    }
}

/// SwiftUI host. Content and style changes go through the engine, not through SwiftUI updates.
struct PrompterTextView: UIViewRepresentable {
    let engine: PrompterEngine
    var cameraClearance: CGFloat = 0
    var readingLineFraction: CGFloat?
    var horizontalInset: CGFloat = 20
    var textBox: TextBox?
    var flip = Flip()
    let onTap: () -> Void
    var onTwoFingerDoubleTap: (() -> Void)?

    func makeUIView(context: Context) -> PrompterView {
        let view = PrompterView()
        apply(to: view)
        engine.attach(view)
        return view
    }

    func updateUIView(_ view: PrompterView, context: Context) {
        apply(to: view)
    }

    private func apply(to view: PrompterView) {
        view.cameraClearance = cameraClearance
        view.readingLineFraction = readingLineFraction
        view.horizontalInset = horizontalInset
        view.textBox = textBox
        view.flip = flip
        view.onTap = onTap
        view.onTwoFingerDoubleTap = onTwoFingerDoubleTap
    }
}

/// Draws glyphs before `spokenCharacterCount` in a faded colour. Display only: moving the
/// boundary never invalidates layout, so line positions and scrolling stay put.
final class SpokenLayoutManager: NSLayoutManager {
    var spokenCharacterCount = 0
    var spokenColor = UIColor(white: 1, alpha: 0.36)
    private var drawingSpoken = false

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        guard spokenCharacterCount > 0, glyphsToShow.length > 0, let storage = textStorage else {
            super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
            return
        }
        let boundary = spokenCharacterCount >= storage.length
            ? numberOfGlyphs
            : glyphIndexForCharacter(at: spokenCharacterCount)
        let start = glyphsToShow.location
        let end = NSMaxRange(glyphsToShow)
        guard boundary > start else {
            super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
            return
        }
        let split = min(boundary, end)
        drawingSpoken = true
        super.drawGlyphs(forGlyphRange: NSRange(location: start, length: split - start), at: origin)
        drawingSpoken = false
        if split < end {
            super.drawGlyphs(forGlyphRange: NSRange(location: split, length: end - split), at: origin)
        }
    }

    override func showCGGlyphs(
        _ glyphs: UnsafePointer<CGGlyph>,
        positions: UnsafePointer<CGPoint>,
        count glyphCount: Int,
        font: UIFont,
        textMatrix: CGAffineTransform,
        attributes: [NSAttributedString.Key: Any] = [:],
        in context: CGContext
    ) {
        // The foreground colour is already set on the context; override it for spoken glyphs.
        if drawingSpoken { context.setFillColor(spokenColor.cgColor) }
        super.showCGGlyphs(glyphs, positions: positions, count: glyphCount, font: font, textMatrix: textMatrix, attributes: attributes, in: context)
    }
}
