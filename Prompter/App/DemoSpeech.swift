import Foundation
import UIKit

/// Stand-in for a voice: launch with `-demoSpeech` and speech mode "hears" the script at about
/// 150 words a minute, the way partial results arrive (growing word list). `-demoPause N` stops
/// for four seconds after N words, like a reader pausing. Lets the fade, the line follow and
/// the scroll be checked and measured without a microphone, in the Simulator or on the iPad
/// (Release too: a launch argument only a developer can pass, so it is inert otherwise).
final class DemoSpeech {
    static var isEnabled: Bool { ProcessInfo.processInfo.arguments.contains("-demoSpeech") }

    private static var pauseAfter: Int? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-demoPause"), i + 1 < args.count else { return nil }
        return Int(args[i + 1])
    }

    private var timer: Timer?
    private var heard: [String] = []

    func start(tokens: [Token], from cursor: Int, onWords: @escaping ([String]) -> Void) {
        stop()
        var spoken = tokens.filter { !$0.isContinuation }.map(\.original)
        // Start at the cursor's word, like a reader resuming mid-script.
        let skip = tokens.prefix(cursor).filter { !$0.isContinuation }.count
        spoken = Array(spoken.dropFirst(skip))
        var index = 0
        let pauseAt = Self.pauseAfter
        var paused = false
        var resumeAt = Date.distantPast
        timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] timer in
            guard let self, index < spoken.count else { timer.invalidate(); return }
            if Date() < resumeAt { return }
            if index == pauseAt, !paused {
                paused = true
                resumeAt = Date().addingTimeInterval(4)
                return
            }
            self.heard.append(spoken[index])
            index += 1
            onWords(self.heard)
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        heard = []
    }
}

#if DEBUG
/// Debug launch arguments for driving the Simulator without taps:
///   -autoplay            start the script run a second after launch
///   -openPanel NAME      textSettings | editor | collapsed | camera
///   -fixedSpeed          start in fixed-speed mode
///   -landscape           rotate to landscape (checks the landscape layout)
enum DebugLaunch {
    static func value(after flag: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static func has(_ flag: String) -> Bool { ProcessInfo.processInfo.arguments.contains(flag) }
}

extension AppModel {
    @MainActor func applyDebugLaunchOptions() async {
        if DebugLaunch.has("-fixedSpeed") { setScrollMode(.fixed) }
        if DebugLaunch.has("-landscape"),
           let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
        }
        switch DebugLaunch.value(after: "-openPanel") {
        case "textSettings": showTextSettings = true
        case "editor": showEditor = true
        case "collapsed": panelCollapsed = true
        case "camera": toggleCamera()
        default: break
        }
        if DebugLaunch.has("-autoplay") {
            try? await Task.sleep(for: .seconds(1))
            togglePlay()
        }
    }
}
#endif
