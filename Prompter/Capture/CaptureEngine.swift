import AVFoundation
import Observation
import os
import QuartzCore
import UIKit

private let log = Logger(subsystem: "com.example.prompter", category: "capture")

/// Camera facts worth seeing on a real phone: Console.app, or `devicectl … launch --console`.
private func diag(_ message: String) {
    log.notice("\(message, privacy: .public)")
    print("[Prompter] \(message)")
}

struct AudioInputOption: Identifiable, Equatable {
    let id: String
    let name: String
}

/// Owns the capture session: front camera, microphone, level meter and recording.
/// One session feeds everything, so the camera, the recording and speech recognition
/// never fight over the microphone.
@Observable
final class CaptureEngine {
    // UI state, main thread only.
    private(set) var isCameraRunning = false
    private(set) var isRecording = false
    private(set) var recordingStartedAt: Date?
    private(set) var audioLevel: Float = 0
    private(set) var inputName = "iPhone Microphone"
    private(set) var inputs: [AudioInputOption] = []
    private(set) var cameraUnavailable = false
    /// Bumped after every reconfiguration so the preview re-applies rotation and mirroring.
    private(set) var configurationID = 0

    /// Main queue. The system interrupted capture (phone call, app in background, error).
    @ObservationIgnored var onInterruption: (() -> Void)?

    @ObservationIgnored let session = AVCaptureSession()
    @ObservationIgnored private let sessionQueue = DispatchQueue(label: "prompter.capture.session")
    @ObservationIgnored private let dataQueue = DispatchQueue(label: "prompter.capture.data", qos: .userInitiated)
    @ObservationIgnored private let videoOutput = AVCaptureVideoDataOutput()
    @ObservationIgnored private let audioOutput = AVCaptureAudioDataOutput()
    @ObservationIgnored private let delegate = SampleDelegate()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    // Session queue only.
    @ObservationIgnored private var videoInput: AVCaptureDeviceInput?
    @ObservationIgnored private var audioInput: AVCaptureDeviceInput?
    @ObservationIgnored private var wantsRunning = false

    // Data queue only.
    @ObservationIgnored private var writer: MovieWriter?
    @ObservationIgnored private var pendingRecording: (url: URL, quality: VideoQuality, completion: (Result<Void, Error>) -> Void)?
    @ObservationIgnored private var lastAudioFormat: CMFormatDescription?
    @ObservationIgnored private var meterLevel: Float = 0
    @ObservationIgnored private var lastMeterPublish: CFTimeInterval = 0

    // Any thread, behind the lock.
    @ObservationIgnored private let handlerLock = NSLock()
    @ObservationIgnored private var sampleHandler: ((CMSampleBuffer) -> Void)?

    // Main thread only: orientation. Apple's rotation coordinator knows how each camera is
    // mounted (iPhone 17's square-sensor front camera differs from older phones).
    @ObservationIgnored private weak var previewLayer: AVCaptureVideoPreviewLayer?
    @ObservationIgnored private var cameraDevice: AVCaptureDevice?
    @ObservationIgnored private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    @ObservationIgnored private var rotationObservation: NSKeyValueObservation?
    @ObservationIgnored private var wantsTallVideo = true

    // Any thread, behind the lock: a take keeps the orientation it started in.
    @ObservationIgnored private let orientationLock = NSLock()
    @ObservationIgnored private var orientationFrozen = false
    // Data queue only: report the first frame's size after each orientation change.
    @ObservationIgnored private var reportNextFrame = false

    init() {
        session.automaticallyConfiguresApplicationAudioSession = false
        videoOutput.alwaysDiscardsLateVideoFrames = false
        videoOutput.setSampleBufferDelegate(delegate, queue: dataQueue)
        audioOutput.setSampleBufferDelegate(delegate, queue: dataQueue)
        delegate.onVideo = { [weak self] buffer in self?.handleVideo(buffer) }
        delegate.onAudio = { [weak self] buffer, connection in self?.handleAudio(buffer, connection) }
        observeSystem()
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    // MARK: - Session shape

    /// Camera on or off, microphone on or off. The camera always brings the microphone.
    func configure(camera: Bool, microphone: Bool, mirrored: Bool) {
        let wantSession = camera || microphone
        sessionQueue.async { [self] in
            wantsRunning = wantSession
            if wantSession { activateRecordingAudioSession() }
            session.beginConfiguration()
            if wantSession, audioInput == nil { addAudio() }
            if camera {
                if videoInput == nil { addVideo() }
                applyVideoConnection(mirrored: mirrored)
            } else {
                removeVideo()
            }
            session.commitConfiguration()
            if wantSession, !session.isRunning { session.startRunning() }
            if !wantSession, session.isRunning { session.stopRunning() }
            let cameraReady = camera && videoInput != nil && session.isRunning
            let cameraMissing = camera && videoInput == nil
            let device = camera ? videoInput?.device : nil
            DispatchQueue.main.async { [self] in
                isCameraRunning = cameraReady
                cameraUnavailable = cameraMissing
                if !wantSession { audioLevel = 0 }
                cameraDevice = device
                updateRotationCoordinator()
                configurationID += 1
                refreshInputs()
            }
        }
    }

    /// Stops capture and routes sound to the speaker for playing a take, even in silent mode.
    func suspendForPlayback() {
        sessionQueue.async { [self] in
            wantsRunning = false
            if session.isRunning { session.stopRunning() }
            let audio = AVAudioSession.sharedInstance()
            try? audio.setCategory(.playback, mode: .moviePlayback)
            try? audio.setActive(true)
            DispatchQueue.main.async { [self] in
                isCameraRunning = false
                audioLevel = 0
            }
        }
    }

    private func activateRecordingAudioSession() {
        let audio = AVAudioSession.sharedInstance()
        do {
            if audio.category != .playAndRecord || audio.mode != .videoRecording {
                // No .allowBluetooth: iOS would drop AirPods-style mics to call-quality audio.
                try audio.setCategory(.playAndRecord, mode: .videoRecording, options: [.defaultToSpeaker, .allowBluetoothA2DP])
            }
            try audio.setActive(true)
        } catch {
            log.error("audio session for recording failed: \(error.localizedDescription, privacy: .public)")
            // Recording still needs a record-capable category; drop the video mode and retry.
            try? audio.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
            try? audio.setActive(true)
        }
    }

    private func addAudio() {
        guard let device = AVCaptureDevice.default(for: .audio),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return }
        session.addInput(input)
        audioInput = input
        if !session.outputs.contains(audioOutput), session.canAddOutput(audioOutput) {
            session.addOutput(audioOutput)
        }
    }

    private func addVideo() {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return }
        session.addInput(input)
        videoInput = input
        // 4K when the camera has it (iPhone 17's front camera does); ProRes needs the pixels.
        if session.canSetSessionPreset(.hd4K3840x2160) {
            session.sessionPreset = .hd4K3840x2160
        } else if session.canSetSessionPreset(.hd1920x1080) {
            session.sessionPreset = .hd1920x1080
        } else {
            session.sessionPreset = .high
        }
        if !session.outputs.contains(videoOutput), session.canAddOutput(videoOutput) {
            session.addOutput(videoOutput)
        }
    }

    private func removeVideo() {
        if let input = videoInput {
            session.removeInput(input)
            videoInput = nil
        }
        if session.outputs.contains(videoOutput) { session.removeOutput(videoOutput) }
    }

    /// Mirrored like the preview so the take matches what was on screen. Rotation comes
    /// from the rotation coordinator (`applyRotation`).
    private func applyVideoConnection(mirrored: Bool) {
        guard let connection = videoOutput.connection(with: .video) else { return }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = mirrored
        }
    }

    // MARK: - Orientation

    /// Main thread. The preview layer on screen; rotation angles are worked out for it.
    func attachPreview(_ layer: AVCaptureVideoPreviewLayer) {
        previewLayer = layer
        updateRotationCoordinator()
    }

    /// Main thread. A tall preview (phone upright) means a portrait take, wide means landscape.
    func previewShapeChanged(tall: Bool) {
        wantsTallVideo = tall
        applyRotation()
    }

    /// Main thread. Re-applies rotation after the preview's connection was rebuilt.
    func refreshPreviewRotation() {
        applyRotation()
    }

    private func updateRotationCoordinator() {
        guard let device = cameraDevice, let layer = previewLayer else {
            rotationObservation = nil
            rotationCoordinator = nil
            return
        }
        if let current = rotationCoordinator, current.device === device, current.previewLayer === layer {
            applyRotation()
            return
        }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: layer)
        rotationCoordinator = coordinator
        rotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.applyRotation() }
        }
        applyRotation()
    }

    /// Main thread. Levels the preview and, between takes, the recorded frames with the
    /// same angle, so a take looks exactly like the screen did.
    private func applyRotation() {
        guard let coordinator = rotationCoordinator else { return }
        let angle = coordinator.videoRotationAngleForHorizonLevelPreview
        if let connection = previewLayer?.connection, connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
        let tall = wantsTallVideo
        sessionQueue.async { [self] in
            guard !isOrientationFrozen else { return }
            if let connection = videoOutput.connection(with: .video), connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
            applyAspectRatio(rotation: angle, tall: tall)
            dataQueue.async { [self] in reportNextFrame = true }
        }
    }

    /// iPhone 17's front camera can output tall or wide video from its square sensor (iOS 26
    /// dynamic aspect ratio). Ask for the framing that matches the screen. The ratio describes
    /// the camera's output before the connection rotates it. Session queue.
    private func applyAspectRatio(rotation: CGFloat, tall: Bool) {
        guard #available(iOS 26.0, *), let device = videoInput?.device else { return }
        let supported = device.activeFormat.supportedDynamicAspectRatios
        let quarterTurn = Int(rotation.rounded()) % 180 != 0
        let wanted: AVCaptureDevice.AspectRatio = (quarterTurn ? !tall : tall) ? .ratio9x16 : .ratio16x9
        diag("camera \(device.localizedName): rotation \(Int(rotation))°, want \(tall ? "tall" : "wide"), ratios \(supported.map(\.rawValue)), current \(device.dynamicAspectRatio?.rawValue ?? "none") \(device.dynamicDimensions.width)x\(device.dynamicDimensions.height)")
        guard supported.contains(wanted), device.dynamicAspectRatio != wanted else { return }
        do {
            try device.lockForConfiguration()
            device.setDynamicAspectRatio(wanted, completionHandler: nil)
            device.unlockForConfiguration()
            diag("dynamic aspect ratio set to \(wanted.rawValue)")
        } catch {
            diag("dynamic aspect ratio failed: \(error.localizedDescription)")
        }
    }

    private var isOrientationFrozen: Bool {
        orientationLock.lock()
        defer { orientationLock.unlock() }
        return orientationFrozen
    }

    private func setOrientationFrozen(_ frozen: Bool) {
        orientationLock.lock()
        orientationFrozen = frozen
        orientationLock.unlock()
    }

    // MARK: - Microphones

    /// Main thread.
    func refreshInputs() {
        let audio = AVAudioSession.sharedInstance()
        inputs = (audio.availableInputs ?? []).map { AudioInputOption(id: $0.uid, name: $0.portName) }
        inputName = audio.currentRoute.inputs.first?.portName ?? inputs.first?.name ?? "No microphone"
    }

    func selectInput(id: String) {
        sessionQueue.async { [self] in
            let audio = AVAudioSession.sharedInstance()
            if let port = audio.availableInputs?.first(where: { $0.uid == id }) {
                try? audio.setPreferredInput(port)
            }
            DispatchQueue.main.async { [self] in refreshInputs() }
        }
    }

    // MARK: - Speech feed

    /// Receives every microphone buffer on the capture queue. Pass nil to stop.
    func setSampleHandler(_ handler: ((CMSampleBuffer) -> Void)?) {
        handlerLock.lock()
        sampleHandler = handler
        handlerLock.unlock()
    }

    // MARK: - Recording

    /// Completion on main once the first frame is in the file (or on failure).
    func startRecording(quality: VideoQuality, completion: @escaping (Result<Void, Error>) -> Void) {
        setOrientationFrozen(true)
        let completion: (Result<Void, Error>) -> Void = { [weak self] result in
            if case .failure = result { self?.orientationReleased() }
            completion(result)
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Prompter-\(Self.fileStamp()).mov")
        try? FileManager.default.removeItem(at: url)
        dataQueue.async { [self] in
            guard writer == nil, pendingRecording == nil else {
                DispatchQueue.main.async { completion(.failure(MovieWriter.Failed(reason: "A recording is already running."))) }
                return
            }
            pendingRecording = (url, quality, completion)
            dataQueue.asyncAfter(deadline: .now() + 3) { [self] in
                guard let pending = pendingRecording, pending.url == url else { return }
                pendingRecording = nil
                DispatchQueue.main.async { pending.completion(.failure(MovieWriter.Failed(reason: "The camera isn't sending video."))) }
            }
        }
    }

    /// Main thread. Between takes the recording follows the screen again.
    private func orientationReleased() {
        setOrientationFrozen(false)
        applyRotation()
    }

    /// Completion on main with the finished file, or nil if nothing was recorded.
    func stopRecording(completion: @escaping (URL?) -> Void) {
        let completion: (URL?) -> Void = { [weak self] url in
            self?.orientationReleased()
            completion(url)
        }
        dataQueue.async { [self] in
            if let pending = pendingRecording {
                pendingRecording = nil
                DispatchQueue.main.async { pending.completion(.failure(MovieWriter.Failed(reason: "Stopped before recording began."))) }
            }
            guard let current = writer else {
                DispatchQueue.main.async { [self] in
                    isRecording = false
                    recordingStartedAt = nil
                    completion(nil)
                }
                return
            }
            writer = nil
            current.finish { url in
                DispatchQueue.main.async { [self] in
                    isRecording = false
                    recordingStartedAt = nil
                    completion(url)
                }
            }
        }
    }

    // MARK: - Sample buffers (data queue)

    private func handleVideo(_ buffer: CMSampleBuffer) {
        if reportNextFrame, let format = CMSampleBufferGetFormatDescription(buffer) {
            reportNextFrame = false
            let size = CMVideoFormatDescriptionGetDimensions(format)
            diag("video frames \(size.width)x\(size.height)")
        }
        if let pending = pendingRecording {
            pendingRecording = nil
            do {
                let newWriter = try MovieWriter(
                    url: pending.url,
                    videoSettings: videoSettings(for: buffer, quality: pending.quality),
                    audioSettings: audioSettings(),
                    audioFormat: lastAudioFormat
                )
                try newWriter.start(at: CMSampleBufferGetPresentationTimeStamp(buffer))
                writer = newWriter
                DispatchQueue.main.async { [self] in
                    isRecording = true
                    recordingStartedAt = Date()
                    pending.completion(.success(()))
                }
            } catch {
                DispatchQueue.main.async { pending.completion(.failure(error)) }
            }
        }
        writer?.appendVideo(buffer)
    }

    private func handleAudio(_ buffer: CMSampleBuffer, _ connection: AVCaptureConnection) {
        lastAudioFormat = CMSampleBufferGetFormatDescription(buffer)
        writer?.appendAudio(buffer)

        handlerLock.lock()
        let handler = sampleHandler
        handlerLock.unlock()
        handler?(buffer)

        let decibels = connection.audioChannels.map(\.averagePowerLevel).max() ?? -160
        meterLevel = LevelMeter.smoothed(previous: meterLevel, target: LevelMeter.normalized(decibels: decibels))
        let now = CACurrentMediaTime()
        if now - lastMeterPublish >= 0.05 {
            lastMeterPublish = now
            let level = meterLevel
            DispatchQueue.main.async { [weak self] in self?.audioLevel = level }
        }
    }

    /// Best codec the output can hand to the writer right now. Asking for recommended
    /// settings of a codec that is not listed throws, so only listed codecs are used.
    private func videoSettings(for buffer: CMSampleBuffer, quality: VideoQuality) -> [String: Any] {
        let available = videoOutput.availableVideoCodecTypesForAssetWriter(writingTo: .mov)
        let preferred: [AVVideoCodecType] = quality == .proRes
            ? [.proRes422HQ, .proRes422, .hevc, .h264]
            : [.hevc, .h264]
        let codec = preferred.first(where: available.contains) ?? .h264
        var settings: [String: Any] = [:]
        if available.contains(codec) {
            settings = videoOutput.recommendedVideoSettings(forVideoCodecType: codec, assetWriterOutputFileType: .mov) ?? [:]
        }
        if let format = CMSampleBufferGetFormatDescription(buffer) {
            let size = CMVideoFormatDescriptionGetDimensions(format)
            settings[AVVideoWidthKey] = Int(size.width)
            settings[AVVideoHeightKey] = Int(size.height)
            diag("recording \(codec.rawValue) at \(size.width)x\(size.height); available \(available.map(\.rawValue))")
        }
        settings[AVVideoCodecKey] = codec
        return settings
    }

    private func audioSettings() -> [String: Any] {
        if let recommended = audioOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mov) {
            return recommended
        }
        return [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: 44_100,
            AVEncoderBitRateKey: 128_000,
        ]
    }

    // MARK: - System events

    private func observeSystem() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refreshInputs()
        })
        observers.append(center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: .main) { [weak self] _ in
            self?.onInterruption?()
        })
        observers.append(center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: .main) { [weak self] note in
            guard let self else { return }
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
            log.error("capture runtime error \(error?.domain ?? "?", privacy: .public) \(error?.code ?? 0)")
            self.onInterruption?()
            if let error = note.userInfo?[AVCaptureSessionErrorKey] as? AVError, error.code == .mediaServicesWereReset {
                self.sessionQueue.async {
                    if self.wantsRunning, !self.session.isRunning { self.session.startRunning() }
                }
            }
        })
    }

    private static func fileStamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.string(from: Date())
    }
}

/// AVFoundation delegates must be NSObjects; this one forwards to the engine.
private final class SampleDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    var onVideo: ((CMSampleBuffer) -> Void)?
    var onAudio: ((CMSampleBuffer, AVCaptureConnection) -> Void)?

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output is AVCaptureVideoDataOutput {
            onVideo?(sampleBuffer)
        } else {
            onAudio?(sampleBuffer, connection)
        }
    }
}
