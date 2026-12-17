import AVFoundation
import os
import Speech

private let log = Logger(subsystem: "com.example.prompter", category: "speech")

/// Speech recognition that keeps going for a whole take. Adapted from Notch Reader's
/// Recognizer: Apple ends buffer requests after roughly a minute, so the task is rotated
/// every 50 s (and restarted after any error) while audio keeps flowing. The last words of
/// each finished task are kept so the aligner sees one continuous stream.
/// Audio arrives as sample buffers from the capture session, the only owner of the mic.
final class SpeechRecognizer {
    let locale: Locale
    var contextualStrings: [String] = []
    /// Most recent words (committed tail + current partial). Main queue.
    var onWords: (([String]) -> Void)?
    /// Recognition cannot run (unavailable, or failing repeatedly). Main queue.
    var onFailure: ((String) -> Void)?
    private(set) var isRunning = false

    private let recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var rotationTimer: Timer?
    private var generation = 0
    private var committed: [String] = []
    private var current: [String] = []
    private var recentFailures: [Date] = []
    /// Cleared when on-device recognition cannot start (model not downloaded, Simulator);
    /// the rest of the run then uses Apple's servers.
    private var preferOnDevice = true
    private var taskIsOnDevice = false
    private var taskHadResult = false
    private let lock = NSLock()

    static let rotationInterval: TimeInterval = 50

    init(locale: Locale) {
        self.locale = locale
        recognizer = SFSpeechRecognizer(locale: locale)
        recognizer?.queue = .main
    }

    static func authorize() async -> SFSpeechRecognizerAuthorizationStatus {
        let status = SFSpeechRecognizer.authorizationStatus()
        guard status == .notDetermined else { return status }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    var isAvailable: Bool { recognizer?.isAvailable ?? false }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        committed = []
        current = []
        recentFailures = []
        rotationTimer = Timer.scheduledTimer(withTimeInterval: Self.rotationInterval, repeats: true) { [weak self] _ in
            self?.rotate()
        }
        startTask()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        rotationTimer?.invalidate()
        rotationTimer = nil
        generation += 1
        lock.lock(); let r = request; request = nil; lock.unlock()
        r?.endAudio()
        task?.cancel()
        task = nil
        committed = []
        current = []
    }

    /// Capture queue.
    func append(_ sampleBuffer: CMSampleBuffer) {
        lock.lock(); let r = request; lock.unlock()
        r?.appendAudioSampleBuffer(sampleBuffer)
    }

    /// Audio engine tap (Simulator microphone).
    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); let r = request; lock.unlock()
        r?.append(buffer)
    }

    // MARK: - Task lifecycle

    private func startTask() {
        guard isRunning else { return }
        guard let recognizer, recognizer.isAvailable else {
            fail("Speech recognition isn't available right now.")
            return
        }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.requiresOnDeviceRecognition = preferOnDevice && recognizer.supportsOnDeviceRecognition
        taskIsOnDevice = req.requiresOnDeviceRecognition
        taskHadResult = false
        req.taskHint = .dictation
        req.addsPunctuation = false
        if !contextualStrings.isEmpty { req.contextualStrings = contextualStrings }
        lock.lock(); request = req; lock.unlock()
        generation += 1
        let gen = generation
        current = []
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            guard let self, gen == self.generation else { return }
            if let result {
                self.taskHadResult = true
                self.current = result.bestTranscription.segments.map(\.substring)
                self.onWords?(self.committed + self.current)
                if result.isFinal { self.taskEnded(error: nil) }
            } else if let error {
                self.taskEnded(error: error)
            }
        }
    }

    /// Swaps in a fresh task before ending the old one, so no audio falls between them.
    /// The old task's late results are ignored (generation check).
    private func rotate() {
        guard isRunning else { return }
        lock.lock(); let oldRequest = request; lock.unlock()
        let oldTask = task
        committed = Array((committed + current).suffix(12))
        current = []
        task = nil
        startTask()
        oldRequest?.endAudio()
        oldTask?.cancel()
    }

    private func taskEnded(error: Error?) {
        committed = Array((committed + current).suffix(12))
        current = []
        task = nil
        lock.lock(); request = nil; lock.unlock()
        guard isRunning else { return }
        if let error = error as NSError? {
            log.error("recognition error \(error.domain, privacy: .public) \(error.code): \(error.localizedDescription, privacy: .public) onDevice=\(self.taskIsOnDevice)")
            // 216 = cancelled, 1110 = no speech detected, 301 = request ended: all routine.
            let routine = [216, 1110, 301].contains(error.code)
            if !routine, taskIsOnDevice, !taskHadResult {
                // The on-device model never started: use Apple's servers instead of giving up.
                log.notice("on-device recognition unavailable, falling back to server recognition")
                preferOnDevice = false
            } else if !routine {
                let now = Date()
                recentFailures = recentFailures.filter { now.timeIntervalSince($0) < 10 } + [now]
                if recentFailures.count >= 5 {
                    fail("Speech recognition keeps failing (\(error.localizedDescription)).")
                    return
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, self.isRunning, self.task == nil else { return }
            self.startTask()
        }
    }

    private func fail(_ message: String) {
        stop()
        // Async so a failure inside start() never re-enters the caller.
        DispatchQueue.main.async { [weak self] in self?.onFailure?(message) }
    }
}
