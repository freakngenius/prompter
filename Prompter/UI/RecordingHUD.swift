import SwiftUI

/// Top centre while the camera is on: timer, input level, and which microphone is live.
struct RecordingHUD: View {
    @Environment(AppModel.self) private var model
    /// Landscape: timer, level and microphone side by side to save height.
    var horizontal = false

    var body: some View {
        if horizontal {
            HStack(spacing: 14) { content }
        } else {
            VStack(spacing: 5) { content }
                .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private var content: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { context in
            Text(TimeFormat.clock(elapsed(at: context.date)))
                .font(.system(size: 17, weight: .semibold, design: .monospaced))
                .foregroundStyle(model.isRecording ? Theme.record : .white.opacity(0.8))
        }
        LevelBars(level: model.capture.audioLevel)
        MicrophoneMenu()
    }

    private func elapsed(at date: Date) -> TimeInterval {
        guard let start = model.capture.recordingStartedAt else { return 0 }
        return date.timeIntervalSince(start)
    }
}

private struct LevelBars: View {
    let level: Float
    private let count = 12

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<count, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Float(i) + 0.5 < level * Float(count) ? Theme.accent : Color.white.opacity(0.22))
                    .frame(width: 4, height: 13)
            }
        }
        .animation(.linear(duration: 0.08), value: level)
        .accessibilityHidden(true)
    }
}

/// Shows the live input; tap to pick another (USB or Lightning mic, wireless lav receiver).
private struct MicrophoneMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let capture = model.capture
        let canSwitch = capture.inputs.count > 1 && !model.isBusy
        Menu {
            ForEach(capture.inputs) { input in
                Button {
                    capture.selectInput(id: input.id)
                } label: {
                    if input.name == capture.inputName {
                        Label(input.name, systemImage: "checkmark")
                    } else {
                        Text(input.name)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(Theme.live)
                    .frame(width: 8, height: 8)
                Text(capture.inputName)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                if canSwitch {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .disabled(!canSwitch)
        .accessibilityLabel("Microphone: \(capture.inputName)")
    }
}
