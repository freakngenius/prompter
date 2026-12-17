import AVFoundation

/// Writes one take with AVAssetWriter. Every call happens on the capture data queue.
/// AVAssetWriter (instead of AVCaptureMovieFileOutput) lets the same audio buffers feed
/// the recording, the level meter and speech recognition at once.
final class MovieWriter {
    let url: URL
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let audioInput: AVAssetWriterInput?
    private var startTime = CMTime.invalid

    struct Failed: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    init(url: URL, videoSettings: [String: Any], audioSettings: [String: Any]?, audioFormat: CMFormatDescription?) throws {
        self.url = url
        // No shouldOptimizeForNetworkUse: it rewrites the whole file on finish, which takes
        // seconds for a long take and the file only goes to Photos.
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)

        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(videoInput) else { throw Failed(reason: "The video format isn't supported.") }
        writer.add(videoInput)

        var audio: AVAssetWriterInput?
        if let audioSettings, writer.canApply(outputSettings: audioSettings, forMediaType: .audio) {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings, sourceFormatHint: audioFormat)
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) {
                writer.add(input)
                audio = input
            }
        }
        audioInput = audio
    }

    var hasAudio: Bool { audioInput != nil }

    /// Starts the file at the first video frame so the take never opens on a black frame.
    func start(at time: CMTime) throws {
        guard writer.startWriting() else {
            throw Failed(reason: writer.error?.localizedDescription ?? "The recording couldn't start.")
        }
        writer.startSession(atSourceTime: time)
        startTime = time
    }

    func appendVideo(_ buffer: CMSampleBuffer) {
        guard writer.status == .writing, videoInput.isReadyForMoreMediaData else { return }
        videoInput.append(buffer)
    }

    func appendAudio(_ buffer: CMSampleBuffer) {
        guard writer.status == .writing, let audioInput, audioInput.isReadyForMoreMediaData else { return }
        guard CMTimeCompare(CMSampleBufferGetPresentationTimeStamp(buffer), startTime) >= 0 else { return }
        audioInput.append(buffer)
    }

    /// Completion runs on an AVFoundation queue with the file URL, or nil when nothing usable was written.
    func finish(_ completion: @escaping (URL?) -> Void) {
        guard writer.status == .writing else {
            writer.cancelWriting()
            completion(nil)
            return
        }
        videoInput.markAsFinished()
        audioInput?.markAsFinished()
        let writer = self.writer
        let url = self.url
        writer.finishWriting {
            completion(writer.status == .completed ? url : nil)
        }
    }
}
