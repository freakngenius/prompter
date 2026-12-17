#if targetEnvironment(simulator)
import AVFoundation

/// The Simulator's AVCaptureSession has no microphone, so speech mode would hear nothing.
/// AVAudioEngine does reach the Mac's microphone. Simulator builds only; on a phone the
/// capture session stays the single owner of the microphone.
final class SimulatorMicrophone {
    struct Unavailable: LocalizedError {
        var errorDescription: String? { "The Mac's microphone isn't available to the Simulator." }
    }

    private let engine = AVAudioEngine()
    private var running = false

    func start(_ onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
        guard !running else { return }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
        try session.setActive(true)
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Unavailable() }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in onBuffer(buffer) }
        engine.prepare()
        try engine.start()
        running = true
    }

    func stop() {
        guard running else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        running = false
    }
}
#endif
