import Foundation
import UIKit

/// The Mac remote steers the prompter through the same methods the on-screen controls use,
/// so it obeys the same rules (nothing moves during a take or a countdown).
extension AppModel: RemoteHost {
    var remoteStatus: RemoteStatus {
        var status = RemoteStatus(
            running: engine.isRunning,
            listening: isListening,
            mode: settings.scrollMode.rawValue,
            speed: settings.speedPercent,
            fontSize: settings.fontSize,
            align: settings.alignment.rawValue,
            flipHorizontal: settings.flipHorizontal,
            flipVertical: settings.flipVertical,
            glass: glassActive,
            words: engine.wordCount
        )
        // Glass mode fills the window, so the box is laid out on the window's size.
        let scene = UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first
        let screen = scene?.keyWindow?.bounds.size ?? scene?.screen.bounds.size ?? .zero
        status.screenWidth = Double(screen.width)
        status.screenHeight = Double(screen.height)
        status.lineHeight = Double(engine.lineHeight)
        if Device.isPad {
            status.box = settings.glassBox?.fitted(
                screenWidth: status.screenWidth, screenHeight: status.screenHeight, lineHeight: status.lineHeight
            ) ?? .standard(screenWidth: status.screenWidth)
            status.boxCustom = settings.glassBox != nil
        }
        return status
    }

    var remoteScript: (text: String, at: Double) { (settings.script, settings.scriptChangedAt) }

    var remotePosition: (line: NSRange, spoken: Int)? { engine.readingPosition() }

    func perform(_ command: RemoteCommand) {
        switch command {
        case let .load(text, at): loadFromRemote(text, at: at)
        case .play: play()
        case .pause: pause()
        case .top: restartFromTop()
        case let .lines(by): moveLines(by)
        case let .seek(at): jump(toCharacter: at)
        case let .set(changes): applyRemoteSettings(changes)
        case .challenge, .welcome, .pending, .paired, .ping: break
        }
    }

    private func applyRemoteSettings(_ changes: RemoteSettings) {
        if let speed = changes.speed { setSpeed(speed) }
        if let raw = changes.mode, let mode = ScrollMode(rawValue: raw) { setScrollMode(mode) }
        if let size = changes.fontSize { setFontSize(size) }
        if let raw = changes.align, let alignment = TextAlign(rawValue: raw) { setAlignment(alignment) }
        switch changes.box {
        case let .set(box): setGlassBox(box)
        case .reset: setGlassBox(nil)
        case nil: break
        }
        if changes.flipHorizontal != nil || changes.flipVertical != nil {
            setFlip(
                horizontal: changes.flipHorizontal ?? settings.flipHorizontal,
                vertical: changes.flipVertical ?? settings.flipVertical
            )
        }
    }
}
