import AVFoundation
import Observation
import SwiftUI
import UIKit

/// Coordinates the prompter, the camera and speech recognition. Main thread.
@Observable
final class AppModel {
    let settings = AppSettings()
    let engine = PrompterEngine()
    let capture = CaptureEngine()
    /// The Mac remote; iPad only, so the iPhone app stays as it was.
    let remote: RemoteLink? = Device.isPad ? RemoteLink() : nil

    var cameraOn = false
    var panelCollapsed = false
    var showTextSettings = false
    var showEditor = false
    var countdown: Int?
    var take: Take?
    var alert: AppAlert?
    private(set) var isListening = false
    private(set) var isStartingRecording = false
    private(set) var isStoppingRecording = false

    @ObservationIgnored private var recognizer: SpeechRecognizer?
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    @ObservationIgnored private var preparingCountdown = false
    /// `-demoSpeech`: a stand-in voice for checking and measuring the scroll.
    @ObservationIgnored private let demoSpeech = DemoSpeech()
    #if targetEnvironment(simulator)
    @ObservationIgnored private let simulatorMic = SimulatorMicrophone()
    #endif

    init() {
        engine.mode = settings.scrollMode
        engine.speedPercent = settings.speedPercent
        engine.setStyle(fontSize: CGFloat(settings.fontSize), alignment: settings.alignment.nsAlignment)
        engine.load(text: settings.script)
        engine.onReachedEnd = { [weak self] in self?.reachedEnd() }
        capture.onInterruption = { [weak self] in self?.captureInterrupted() }
        remote?.host = self
    }

    /// The screen is up: keep it awake if it should be, and look for the Mac.
    func appeared() {
        updateIdleTimer()
        remote?.start()
    }

    // MARK: - State for the UI

    var isRecording: Bool { capture.isRecording }
    /// Countdown or take in progress: most controls lock.
    var isBusy: Bool { isRecording || countdown != nil || isStartingRecording || isStoppingRecording }
    /// Script mode (camera off) is scrolling or listening.
    var isPlaying: Bool { engine.isRunning }
    /// A take is rolling but the script was paused with a tap.
    var isPaused: Bool { isRecording && !isStoppingRecording && !engine.isRunning }
    var canRecord: Bool {
        if isRecording || countdown != nil { return !isStoppingRecording }
        return cameraOn && capture.isCameraRunning && !isBusy
    }
    /// iPad under the glass: the script alone, black and flipped.
    var glassActive: Bool { Device.isPad && settings.glassMode }

    // MARK: - Script mode

    func togglePlay() {
        guard !cameraOn, !isBusy else { return }
        if engine.isRunning {
            stopScriptRun()
        } else {
            Task { @MainActor in await startScriptRun() }
        }
    }

    @MainActor private func startScriptRun() async {
        guard !engine.tokens.isEmpty else { return }
        if settings.scrollMode == .speech {
            guard await ensureSpeechAccess() else { return }
            guard !cameraOn, !isBusy, !engine.isRunning else { return }
            startListening()
        }
        engine.start()
        updateIdleTimer()
    }

    private func stopScriptRun() {
        engine.pause()
        stopListening()
        updateIdleTimer()
    }

    /// The Mac remote says which state it wants, so a repeated press never inverts it.
    func play() {
        if !engine.isRunning { togglePlay() }
    }

    func pause() {
        if engine.isRunning { togglePlay() }
    }

    func textTapped() {
        if isRecording {
            guard !isStoppingRecording else { return }
            if engine.isRunning { engine.pause() } else { engine.resume() }
        } else if !cameraOn {
            togglePlay()
        }
    }

    func moveLines(_ delta: Int) {
        guard !isBusy else { return }
        engine.moveLines(delta)
    }

    func restartFromTop() {
        guard !isBusy else { return }
        engine.restart()
    }

    func jump(toCharacter offset: Int) {
        guard !isBusy else { return }
        engine.jump(toCharacter: offset)
    }

    private func reachedEnd() {
        // A take keeps rolling past the last line; a practice run stops by itself.
        guard !isRecording, engine.isRunning else { return }
        stopScriptRun()
    }

    // MARK: - Camera

    func toggleCamera() {
        guard !isBusy else { return }
        if cameraOn {
            cameraOn = false
            capture.configure(camera: false, microphone: isListening, mirrored: settings.mirrorVideo)
            updateIdleTimer()
        } else {
            Task { @MainActor in await turnCameraOn() }
        }
    }

    @MainActor private func turnCameraOn() async {
        guard await Permissions.camera() else { alert = .cameraDenied; return }
        guard await Permissions.microphone() else { alert = .micDenied; return }
        guard !cameraOn, !isBusy else { return }
        if engine.isRunning { stopScriptRun() }
        cameraOn = true
        capture.configure(camera: true, microphone: true, mirrored: settings.mirrorVideo)
        updateIdleTimer()
    }

    // MARK: - Recording

    func recordTapped() {
        if isRecording {
            stopRecording()
        } else if countdown != nil {
            cancelCountdown()
        } else {
            Task { @MainActor in await beginCountdown() }
        }
    }

    @MainActor private func beginCountdown() async {
        // Two quick taps must not start two countdowns while the first waits on permissions.
        guard canRecord, !preparingCountdown else { return }
        preparingCountdown = true
        defer { preparingCountdown = false }
        let follow = settings.scrollMode == .speech && !engine.tokens.isEmpty
        if follow {
            guard await ensureSpeechAccess() else { return }
            guard canRecord else { return }
        }
        if let free = Storage.freeBytes(), free < 2_000_000_000 {
            alert = AppAlert(
                title: "Not enough space",
                message: "Only \(Storage.format(free)) free. Free up space, or switch Video to HEVC in Settings for smaller files."
            )
            return
        }
        showTextSettings = false
        // The take records in the orientation it starts in.
        OrientationLock.freezeCurrent()
        if engine.isAtEnd { engine.restart() }
        // Warm the recogniser up during the countdown so the first words are caught.
        if follow { startListening() }
        countdownTask?.cancel()
        countdown = 3
        Haptics.tick()
        countdownTask = Task { @MainActor [weak self] in
            for next in [2, 1] {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, self.countdown != nil else { return }
                self.countdown = next
                Haptics.tick()
            }
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled, self.countdown != nil else { return }
            self.countdownFinished()
        }
        updateIdleTimer()
    }

    private func countdownFinished() {
        countdownTask = nil
        countdown = nil
        isStartingRecording = true
        capture.startRecording(quality: settings.videoQuality) { [weak self] result in
            guard let self else { return }
            self.isStartingRecording = false
            // Stopped (or backgrounded) before the first frame: stopRecording cleans up.
            guard !self.isStoppingRecording else { return }
            switch result {
            case .success:
                Haptics.thump()
                self.engine.resume()
            case .failure(let error):
                self.stopListening()
                OrientationLock.release()
                self.alert = AppAlert(title: "Recording didn't start", message: error.localizedDescription)
            }
            self.updateIdleTimer()
        }
    }

    func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        countdown = nil
        OrientationLock.release()
        stopListening()
        updateIdleTimer()
    }

    func stopRecording() {
        guard isRecording || isStartingRecording, !isStoppingRecording else { return }
        let hadStarted = isRecording
        isStoppingRecording = true
        engine.pause()
        stopListening()
        // Finishing the file must survive the app leaving the screen (lock, call, home).
        let finishing = BackgroundTask.begin("Finish take")
        capture.stopRecording { [weak self] url in
            defer { finishing.end() }
            OrientationLock.release()
            guard let self else { return }
            self.isStoppingRecording = false
            Haptics.thump()
            self.updateIdleTimer()
            guard let url else {
                if hadStarted {
                    self.alert = AppAlert(title: "Nothing was recorded", message: "The take was too short or the camera stopped.")
                }
                return
            }
            self.capture.suspendForPlayback()
            self.take = Take(url: url)
        }
    }

    /// The preview closed (it keeps or deletes the file itself).
    func takeDismissed() {
        if cameraOn {
            capture.configure(camera: true, microphone: true, mirrored: settings.mirrorVideo)
        }
        updateIdleTimer()
    }

    private func captureInterrupted() {
        if countdown != nil { cancelCountdown() }
        if isRecording || isStartingRecording { stopRecording() }
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .background:
            remote?.stop()
            if countdown != nil { cancelCountdown() }
            if isRecording || isStartingRecording {
                stopRecording()
            } else if engine.isRunning {
                stopScriptRun()
            }
        case .active:
            if cameraOn, take == nil, !isBusy {
                capture.configure(camera: true, microphone: true, mirrored: settings.mirrorVideo)
            }
            capture.refreshInputs()
            updateIdleTimer()
            remote?.start()
        default:
            break
        }
    }

    // MARK: - Settings

    func setFontSize(_ size: Double) {
        let clamped = min(AppSettings.fontSizeRange.upperBound, max(AppSettings.fontSizeRange.lowerBound, size.rounded()))
        guard clamped != settings.fontSize else { return }
        settings.fontSize = clamped
        engine.setStyle(fontSize: CGFloat(clamped), alignment: settings.alignment.nsAlignment)
    }

    func setAlignment(_ alignment: TextAlign) {
        // A rebuild puts the reading line back at a line start: a jolt for nothing.
        guard alignment != settings.alignment else { return }
        settings.alignment = alignment
        engine.setStyle(fontSize: CGFloat(settings.fontSize), alignment: alignment.nsAlignment)
    }

    /// Glass mode's text box from the Mac canvas; nil puts back the standard layout. The view
    /// keeps the line being read on the reading line while the box changes.
    func setGlassBox(_ box: TextBox?) {
        guard Device.isPad, box != settings.glassBox else { return }
        settings.glassBox = box
    }

    func setScrollMode(_ mode: ScrollMode) {
        guard mode != settings.scrollMode, !isBusy else { return }
        if engine.isRunning { stopScriptRun() }
        settings.scrollMode = mode
        engine.mode = mode
        engine.modeChanged()
    }

    func stepSpeed(_ direction: Int) {
        setSpeed(ScrollSpeed.stepped(settings.speedPercent, by: direction))
    }

    func setSpeed(_ percent: Int) {
        settings.speedPercent = ScrollSpeed.clamp(percent)
        engine.speedPercent = settings.speedPercent
    }

    func setGlassMode(_ on: Bool) {
        guard on != settings.glassMode, !isBusy else { return }
        if on {
            if cameraOn { toggleCamera() }
            showTextSettings = false
            showEditor = false
        }
        settings.glassMode = on
        updateIdleTimer()
    }

    func setFlip(horizontal: Bool, vertical: Bool) {
        settings.flipHorizontal = horizontal
        settings.flipVertical = vertical
    }

    func setLocale(_ id: String) {
        guard id != settings.localeID else { return }
        settings.localeID = id
        if isListening { startListening() }
    }

    func setVideoQuality(_ quality: VideoQuality) {
        guard !isBusy else { return }
        settings.videoQuality = quality
    }

    func setMirror(_ on: Bool) {
        settings.mirrorVideo = on
        if cameraOn, !isBusy {
            capture.configure(camera: true, microphone: true, mirrored: on)
        }
    }

    func updateScript(_ text: String) {
        guard !isBusy else { return }
        if engine.isRunning { stopScriptRun() }
        if text != settings.script { settings.scriptChangedAt = Date().timeIntervalSince1970 * 1000 }
        settings.script = text
        engine.load(text: text)
    }

    /// A script loaded on the Mac. It keeps the Mac's timestamp, so the two copies compare equal.
    func loadFromRemote(_ text: String, at: Double) {
        guard !isBusy else { return }
        if engine.isRunning { stopScriptRun() }
        settings.script = text
        settings.scriptChangedAt = at
        engine.load(text: text)
    }

    // MARK: - Speech

    @MainActor private func ensureSpeechAccess() async -> Bool {
        if DemoSpeech.isEnabled { return true }
        guard await Permissions.microphone() else { alert = .micDenied; return false }
        guard await SpeechRecognizer.authorize() == .authorized else { alert = .speechDenied; return false }
        return true
    }

    private func startListening() {
        if DemoSpeech.isEnabled {
            demoSpeech.start(tokens: engine.tokens, from: engine.cursor) { [weak self] words in self?.engine.heard(words) }
            isListening = true
            return
        }
        recognizer?.stop()
        let recognizer = SpeechRecognizer(locale: Locale(identifier: settings.localeID))
        recognizer.contextualStrings = engine.contextualStrings
        recognizer.onWords = { [weak self] words in self?.engine.heard(words) }
        recognizer.onFailure = { [weak self] message in self?.speechFailed(message) }
        self.recognizer = recognizer
        #if targetEnvironment(simulator)
        if !cameraOn {
            do {
                try simulatorMic.start { [weak recognizer] buffer in recognizer?.append(buffer) }
            } catch {
                alert = AppAlert(title: "No microphone", message: error.localizedDescription)
            }
            recognizer.start()
            isListening = true
            return
        }
        #endif
        capture.setSampleHandler { [weak recognizer] buffer in recognizer?.append(buffer) }
        capture.configure(camera: cameraOn, microphone: true, mirrored: settings.mirrorVideo)
        recognizer.start()
        isListening = true
    }

    private func stopListening() {
        demoSpeech.stop()
        #if targetEnvironment(simulator)
        simulatorMic.stop()
        #endif
        capture.setSampleHandler(nil)
        recognizer?.stop()
        recognizer = nil
        guard isListening else { return }
        isListening = false
        if !cameraOn {
            capture.configure(camera: false, microphone: false, mirrored: settings.mirrorVideo)
        }
    }

    /// Keep scrolling at a fixed pace rather than leave a frozen script mid-take.
    private func speechFailed(_ message: String) {
        let wasRunning = engine.isRunning
        stopListening()
        settings.scrollMode = .fixed
        engine.mode = .fixed
        engine.modeChanged()
        if wasRunning { engine.resume() }
        alert = AppAlert(title: "Switched to fixed speed", message: message)
        updateIdleTimer()
    }

    /// The glass screen must never sleep: nobody touches the iPad under the hood.
    func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = cameraOn || engine.isRunning || isBusy || isListening || glassActive
    }
}
