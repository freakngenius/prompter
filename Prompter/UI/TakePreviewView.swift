import AVFoundation
import Observation
import SwiftUI
import UIKit

/// After a take: tap the video to play or pause, Save Video puts it straight into Photos.
struct TakePreviewView: View {
    let take: Take
    @Environment(\.dismiss) private var dismiss
    @State private var player: TakePlayer
    @State private var saveState = SaveState.idle
    @State private var confirmDiscard = false
    @State private var confirmDelete = false
    @State private var saveError: String?

    enum SaveState { case idle, saving, saved }

    init(take: Take) {
        self.take = take
        _player = State(initialValue: TakePlayer(url: take.url))
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                IconCircleButton(systemName: "xmark", label: "Close") { close() }
                Spacer()
                IconCircleButton(systemName: "trash", label: "Delete take") { confirmDelete = true }
            }
            .padding(.horizontal, 16)

            PlayerLayerView(player: player.player)
                .aspectRatio(player.aspectRatio, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    if !player.isPlaying && saveState != .saved {
                        Image(systemName: "play.fill")
                            .font(.system(size: 40))
                            .foregroundStyle(.white)
                            .padding(26)
                            .background(Circle().fill(.black.opacity(0.45)))
                            .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .bottom) {
                    ProgressView(value: player.progress)
                        .tint(.white)
                        .padding(14)
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                // Once saved, the file has moved into Photos.
                .onTapGesture { if saveState != .saved { player.toggle() } }
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(player.isPlaying ? "Pause take" : "Play take")
                .padding(.horizontal, 24)
                .frame(maxHeight: .infinity)

            Text(saveState == .saved ? "Saved. Watch it in Photos." : player.summary)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.55))
                .monospacedDigit()

            saveButton
        }
        .padding(.bottom, 12)
        .background(Theme.background.ignoresSafeArea())
        .confirmationDialog("Discard this take?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Save Video") { Task { await save(thenClose: true) } }
            Button("Discard", role: .destructive) { discardAndClose() }
            Button("Keep Reviewing", role: .cancel) {}
        } message: {
            Text("It isn't in Photos yet.")
        }
        .confirmationDialog("Delete this take?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { discardAndClose() }
            Button("Cancel", role: .cancel) {}
        }
        .alert(
            "Couldn't save",
            isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })
        ) {
            if saveError == PhotoSaver.Denied().errorDescription {
                Button("Open Settings") { Permissions.openSettings() }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
        .onDisappear { player.teardown() }
    }

    private var saveButton: some View {
        Button {
            Task { await save(thenClose: false) }
        } label: {
            HStack(spacing: 10) {
                switch saveState {
                case .idle:
                    Image(systemName: "square.and.arrow.down")
                    Text("Save Video")
                case .saving:
                    ProgressView().tint(.white)
                    Text("Saving…")
                case .saved:
                    Image(systemName: "checkmark.circle.fill")
                    Text("Saved to Photos")
                }
            }
            .font(.system(size: 19, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 30)
            .frame(height: 56)
            .background(Capsule().fill(saveState == .saved ? Theme.live.opacity(0.8) : Theme.accent))
        }
        .buttonStyle(.plain)
        .disabled(saveState != .idle)
    }

    @MainActor private func save(thenClose: Bool) async {
        guard saveState == .idle else { return }
        saveState = .saving
        player.pause()
        do {
            try await PhotoSaver.save(videoAt: take.url)
            saveState = .saved
            Haptics.success()
            if thenClose { discardAndClose() }
        } catch {
            saveState = .idle
            saveError = error.localizedDescription
        }
    }

    private func close() {
        if saveState == .saved {
            discardAndClose()
        } else {
            confirmDiscard = true
        }
    }

    /// The file lives in tmp; once it is in Photos (or discarded) it goes.
    private func discardAndClose() {
        player.teardown()
        try? FileManager.default.removeItem(at: take.url)
        dismiss()
    }
}

@Observable
final class TakePlayer {
    let player: AVPlayer
    private(set) var isPlaying = false
    private(set) var progress: Double = 0
    private(set) var duration: Double = 0
    private(set) var videoSize = CGSize(width: 1080, height: 1920)
    private(set) var codec = ""

    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var statusObserver: NSKeyValueObservation?

    init(url: URL) {
        let item = AVPlayerItem(url: url)
        player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] time in
            guard let self, self.duration > 0 else { return }
            self.progress = min(1, max(0, time.seconds / self.duration))
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            self?.isPlaying = false
            self?.progress = 1
        }
        // Calls, Siri or leaving the app pause the player; keep the play icon honest.
        statusObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let playing = player.timeControlStatus != .paused
            DispatchQueue.main.async { self?.isPlaying = playing }
        }
        Task { @MainActor [weak self] in
            let asset = AVURLAsset(url: url)
            let seconds = (try? await asset.load(.duration))?.seconds ?? 0
            let track = try? await asset.loadTracks(withMediaType: .video).first
            let size = try? await track?.load(.naturalSize)
            let formats = (try? await track?.load(.formatDescriptions)) ?? []
            guard let self else { return }
            self.duration = seconds.isFinite ? seconds : 0
            if let size, size.width > 0, size.height > 0 { self.videoSize = size }
            if let format = formats.first { self.codec = Self.codecName(CMFormatDescriptionGetMediaSubType(format)) }
        }
    }

    var aspectRatio: CGFloat { videoSize.width / videoSize.height }

    var summary: String {
        let length = duration > 0 ? TimeFormat.short(duration) : "…"
        let parts = [length, "\(Int(videoSize.width))×\(Int(videoSize.height))", codec].filter { !$0.isEmpty }
        return parts.joined(separator: " · ")
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    static func codecName(_ code: FourCharCode) -> String {
        switch code {
        case kCMVideoCodecType_AppleProRes422HQ: return "ProRes 422 HQ"
        case kCMVideoCodecType_AppleProRes422: return "ProRes 422"
        case kCMVideoCodecType_AppleProRes422LT: return "ProRes 422 LT"
        case kCMVideoCodecType_AppleProRes422Proxy: return "ProRes 422 Proxy"
        case kCMVideoCodecType_HEVC: return "HEVC"
        case kCMVideoCodecType_H264: return "H.264"
        default: return ""
        }
    }

    func toggle() {
        if isPlaying {
            player.pause()
            isPlaying = false
            return
        }
        if progress >= 0.999 {
            player.seek(to: .zero)
            progress = 0
        }
        player.play()
        isPlaying = true
    }

    func teardown() {
        statusObserver?.invalidate()
        statusObserver = nil
        player.pause()
        isPlaying = false
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
    }
}

struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerUIView {
        let view = PlayerUIView()
        view.backgroundColor = .black
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ view: PlayerUIView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
}

final class PlayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer {
        // layerClass guarantees the type.
        layer as! AVPlayerLayer
    }
}
