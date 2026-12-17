import Observation
import QuartzCore
import UIKit

/// Decides where the script is: follows recognised speech through the Aligner, or scrolls
/// at a fixed pace. Owns no audio; the app model feeds it words.
@Observable
final class PrompterEngine {
    private(set) var tokens: [Token] = []
    /// Tokens before this index have been spoken (speech mode).
    private(set) var cursor = 0
    private(set) var isRunning = false
    private(set) var wordCount = 0
    var mode: ScrollMode = .speech
    var speedPercent = ScrollSpeed.defaultPercent
    /// Main queue. Speech reached the last word, or the fixed scroll reached the last line.
    @ObservationIgnored var onReachedEnd: (() -> Void)?

    @ObservationIgnored private var text = ""
    @ObservationIgnored private var aligner: Aligner?
    @ObservationIgnored private weak var view: PrompterView?
    @ObservationIgnored private var font = Fonts.prompter(size: 27)
    /// One line of script at the current size, for the Mac canvas.
    var lineHeight: CGFloat { font.lineHeight }
    @ObservationIgnored private var alignment: NSTextAlignment = .center
    @ObservationIgnored private var averageCharacterWidth: CGFloat = 13
    @ObservationIgnored private let driver = FrameDriver()
    /// Launched with `-frameTrace`: every frame's position goes to Documents/frame-trace.csv.
    @ObservationIgnored private let trace: FrameTrace? = FrameTrace.isEnabled ? FrameTrace() : nil
    /// Token whose line belongs on the reading line (speech mode and restores).
    @ObservationIgnored private var anchor = 0
    /// Speech mode's glide toward the reader.
    @ObservationIgnored private var follower = ScrollFollower(window: 1.3)
    /// Where the glide last put the reading line; nil until it next writes.
    @ObservationIgnored private var followed: Double?
    @ObservationIgnored private var reportedEnd = false

    init() {
        driver.onFrame = { [weak self] link, dt in self?.frame(link, dt) }
    }

    // MARK: - Setup

    func load(text: String) {
        self.text = text
        tokens = Tokenizer.tokenize(text)
        wordCount = Tokenizer.wordCount(tokens)
        aligner = Aligner(scriptTokens: tokens.map(\.text))
        cursor = 0
        anchor = 0
        view?.setContent(text: text, tokens: tokens, font: font, alignment: alignment)
        view?.scroll(toToken: 0, animated: false)
    }

    func setStyle(fontSize: CGFloat, alignment: NSTextAlignment) {
        let keep = view?.tokenAtReadingLine() ?? anchor
        font = Fonts.prompter(size: fontSize)
        averageCharacterWidth = Fonts.averageCharacterWidth(font)
        self.alignment = alignment
        guard let view else { return }
        view.setContent(text: text, tokens: tokens, font: font, alignment: alignment)
        view.setSpoken(upToToken: mode == .speech ? cursor : 0)
        view.scroll(toToken: keep, animated: false)
    }

    func attach(_ view: PrompterView) {
        self.view = view
        view.onUserScrollBegan = { [weak self] in self?.userScrollBegan() }
        view.onUserScrollEnded = { [weak self] in self?.userScrollEnded() }
        view.onFirstLayout = { [weak self, weak view] in
            guard let self, let view else { return }
            view.scroll(toToken: self.anchor, animated: false)
        }
        view.setContent(text: text, tokens: tokens, font: font, alignment: alignment)
        view.setSpoken(upToToken: mode == .speech ? cursor : 0)
    }

    var contextualStrings: [String] { ScriptVocabulary.contextualStrings(tokens) }

    // MARK: - Running

    /// Speech mode: the last word is spoken. Fixed mode: the last line reached the reading line.
    var isAtEnd: Bool {
        guard !tokens.isEmpty else { return true }
        switch mode {
        case .speech: return cursor >= max(1, tokens.count - 1)
        case .fixed: return view?.isAtEnd ?? false
        }
    }

    /// Starts prompting. A finished script starts again from the top.
    func start() {
        guard !tokens.isEmpty else { return }
        // A fixed scroll starts writing the offset next frame, which would cancel an animation.
        if isAtEnd { restart(animated: mode == .speech) }
        resume()
    }

    /// Continues from where it stopped (tap to resume mid-take).
    func resume() {
        isRunning = true
        switch mode {
        case .speech:
            aligner?.reset(cursor: cursor)
            followed = nil
            driver.start()
        case .fixed:
            driver.start()
        }
    }

    func pause() {
        isRunning = false
        // Speech's glide still lands on the last word heard; its frames stop once it rests.
        if mode == .fixed || follower.isResting { driver.stop() }
        trace?.flush()
    }

    func restart() {
        restart(animated: !(isRunning && mode == .fixed))
    }

    func restart(animated: Bool) {
        setCursor(0)
        view?.scroll(toToken: 0, animated: animated)
    }

    /// Mode switch while stopped: speech picks up at the line on the reading line.
    func modeChanged() {
        if let view { follower.reset(to: Double(view.shownOffset)) }
        pause()
        guard let view else { return }
        switch mode {
        case .speech:
            setCursor(view.tokenAtReadingLine())
        case .fixed:
            view.setSpoken(upToToken: 0)
        }
    }

    // MARK: - Speech

    /// Main queue. The recogniser's latest words.
    func heard(_ words: [String]) {
        guard isRunning, mode == .speech, let aligner, let view, !view.isUserInteracting else { return }
        guard let newCursor = aligner.update(words: words, at: ProcessInfo.processInfo.systemUptime) else { return }
        cursor = newCursor
        view.setSpoken(upToToken: newCursor)
        anchor = max(0, newCursor - 1)
        // The glide carries the text there over the next frames. A longer ease-in from a
        // standstill left the first visible pixel 0.3 s behind a resumed voice, and the last
        // move settling past the 1.5 s the reader expects.
        syncFollower(view)
        follower.setTarget(Double(view.followOffset(forToken: newCursor)), at: CACurrentMediaTime())
        if newCursor >= tokens.count { onReachedEnd?() }
    }

    private func setCursor(_ token: Int) {
        cursor = min(max(0, token), tokens.count)
        anchor = min(cursor, max(0, tokens.count - 1))
        aligner?.reset(cursor: cursor)
        view?.setSpoken(upToToken: mode == .speech ? cursor : 0)
    }

    // MARK: - Manual moves

    /// Back or forward whole lines (transport buttons).
    func moveLines(_ delta: Int) {
        guard let view, !tokens.isEmpty else { return }
        let target = view.token(movingLines: delta, from: view.tokenAtReadingLine())
        if mode == .speech { setCursor(target) }
        anchor = target
        // A running fixed scroll would fight an animation, so jump.
        view.scroll(toToken: target, animated: !(isRunning && mode == .fixed))
    }

    /// Puts the line holding character `offset` on the reading line (a click on the Mac);
    /// speech picks up from the start of that line.
    func jump(toCharacter offset: Int) {
        guard let view, !tokens.isEmpty else { return }
        let token = ScriptPosition.tokenIndex(atUTF16Offset: offset, in: tokens, text: text)
        let target = view.token(movingLines: 0, from: token)
        if mode == .speech { setCursor(target) }
        anchor = target
        view.scroll(toToken: target, animated: !(isRunning && mode == .fixed))
    }

    /// The visual line on the reading line and how much text speech has faded, as UTF-16
    /// offsets into the script. Nil until the view has a size.
    func readingPosition() -> (line: NSRange, spoken: Int)? {
        guard let view, let line = view.readingLineCharacterRange() else { return nil }
        return (line, view.spokenCharacterCount)
    }

    private func userScrollBegan() {}

    private func userScrollEnded() {
        guard let view, mode == .speech else { return }
        // Reading resumes from the line the user dragged onto the reading line.
        let target = view.tokenAtReadingLine()
        setCursor(target)
        view.scroll(toToken: target, animated: true)
    }

    private func frame(_ link: CADisplayLink, _ dt: CFTimeInterval) {
        defer { record(link) }
        guard let view else { return }
        switch mode {
        case .speech: glide(view, at: link.targetTimestamp)
        case .fixed: scrollFixed(view, dt)
        }
    }

    // MARK: - Speech glide

    /// One frame of speech mode, positioned for when the frame reaches the screen.
    private func glide(_ view: PrompterView, at time: CFTimeInterval) {
        syncFollower(view)
        guard !view.isUserInteracting, !view.isAnimatingScroll else { return }
        let y = follower.position(at: time)
        if y != followed { view.follow(to: CGFloat(y)) }
        followed = y
        if !isRunning, follower.isResting { driver.stop() }
    }

    /// A drag, a manual move or a new layout moved the text: the glide carries on from where
    /// it is now, and holds there until the next word.
    private func syncFollower(_ view: PrompterView) {
        let shown = Double(view.shownOffset)
        let movedElsewhere = followed.map { abs($0 - shown) > Double(view.pixel) } ?? true
        if movedElsewhere || view.isUserInteracting || view.isAnimatingScroll {
            follower.reset(to: shown)
            followed = shown
        }
    }

    // MARK: - Fixed speed

    private func scrollFixed(_ view: PrompterView, _ dt: CFTimeInterval) {
        guard isRunning, dt > 0, !view.isUserInteracting else { return }
        let pointsPerSecond = ScrollSpeed.pointsPerSecond(
            percent: speedPercent,
            lineHeight: Double(view.lineHeight),
            textWidth: Double(view.textWidth),
            averageCharacterWidth: Double(averageCharacterWidth)
        )
        // Past the end the scroll holds (a drag back up lets it roll again); report arrival once.
        let moving = view.advance(by: CGFloat(pointsPerSecond * dt))
        if !moving, !reportedEnd { onReachedEnd?() }
        reportedEnd = !moving
    }

    private func record(_ link: CADisplayLink) {
        guard let trace, let view else { return }
        trace.record(
            link: link,
            shown: view.shownOffset,
            exact: mode == .fixed ? view.exactOffset : followed,
            running: isRunning,
            speech: mode == .speech,
            cursor: cursor,
            goal: mode == .speech ? follower.target : nil
        )
    }
}

/// CADisplayLink needs an NSObject target; this one forwards frame intervals.
final class FrameDriver: NSObject {
    var onFrame: ((CADisplayLink, CFTimeInterval) -> Void)?
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0

    func start() {
        guard link == nil else { return }
        last = 0
        let link = CADisplayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func step(_ link: CADisplayLink) {
        let dt = last == 0 ? 0 : min(0.1, link.timestamp - last)
        last = link.timestamp
        onFrame?(link, dt)
    }
}
