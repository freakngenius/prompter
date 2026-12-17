import SwiftUI

/// Bottom panel: scroll mode, language or speed, then text settings / play or record / camera.
struct ControlPanel: View {
    @Environment(AppModel.self) private var model
    var landscape = false

    var body: some View {
        if landscape {
            landscapeBody
        } else {
            portraitBody
        }
    }

    /// Landscape leaves little height, so everything sits in one row.
    private var landscapeBody: some View {
        HStack(spacing: 10) {
            SquareIconButton(systemName: "slider.horizontal.3", label: "Text settings") {
                model.showTextSettings = true
            }
            ScrollModeMenu()
                .frame(maxWidth: 220)
            Group {
                if model.settings.scrollMode == .speech {
                    LanguageMenu()
                } else {
                    SpeedStepper(compact: true)
                }
            }
            .frame(maxWidth: 200)
            Spacer(minLength: 4)
            if model.cameraOn {
                RecordButton()
            } else {
                Transport()
            }
            Spacer(minLength: 4)
            SquareIconButton(
                systemName: model.cameraOn ? "camera.fill" : "camera",
                label: model.cameraOn ? "Turn camera off" : "Turn camera on",
                active: model.cameraOn
            ) {
                model.toggleCamera()
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 30, style: .continuous).fill(Theme.panel.opacity(model.cameraOn ? 0.92 : 1)))
        .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(Theme.stroke))
    }

    private var portraitBody: some View {
        VStack(spacing: 12) {
            VStack(spacing: 8) {
                ScrollModeMenu()
                if model.settings.scrollMode == .speech {
                    LanguageMenu()
                } else {
                    SpeedStepper()
                }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Theme.inner))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Theme.stroke))

            HStack {
                SquareIconButton(systemName: "slider.horizontal.3", label: "Text settings") {
                    model.showTextSettings = true
                }
                Spacer()
                if model.cameraOn {
                    RecordButton()
                } else {
                    Transport()
                }
                Spacer()
                SquareIconButton(
                    systemName: model.cameraOn ? "camera.fill" : "camera",
                    label: model.cameraOn ? "Turn camera off" : "Turn camera on",
                    active: model.cameraOn
                ) {
                    model.toggleCamera()
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 34, style: .continuous).fill(Theme.panel.opacity(model.cameraOn ? 0.92 : 1)))
        .overlay(RoundedRectangle(cornerRadius: 34, style: .continuous).strokeBorder(Theme.stroke))
    }
}

private struct ScrollModeMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let current = model.settings.scrollMode
        Menu {
            ForEach(ScrollMode.allCases) { mode in
                Button {
                    model.setScrollMode(mode)
                } label: {
                    Label(mode.title, systemImage: mode == current ? "checkmark" : mode.symbol)
                }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: current.symbol)
                    .foregroundStyle(Theme.accent)
                Text(current.title)
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.control.opacity(0.45)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.accent.opacity(0.65), lineWidth: 1.2))
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Scroll mode: \(current.title)")
    }
}

private struct LanguageMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let current = SpeechLanguages.language(for: model.settings.localeID)
        Menu {
            ForEach(SpeechLanguages.available) { language in
                Button {
                    model.setLocale(language.id)
                } label: {
                    if language.id == current.id {
                        Label("\(language.flag)  \(language.name)", systemImage: "checkmark")
                    } else {
                        Text("\(language.flag)  \(language.name)")
                    }
                }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "waveform")
                    .foregroundStyle(Theme.accent)
                    .symbolEffect(.variableColor.iterative, isActive: model.isListening)
                Text(current.flag)
                Text(current.shortName)
                    .font(.system(size: 18, weight: .semibold))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 44)
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.stroke))
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Speech language: \(current.name)")
    }
}

private struct SpeedStepper: View {
    @Environment(AppModel.self) private var model
    /// Landscape row: no words-a-minute caption, narrower buttons.
    var compact = false

    var body: some View {
        let percent = model.settings.speedPercent
        HStack {
            Button {
                model.stepSpeed(-1)
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 20, weight: .semibold))
                    .frame(width: compact ? 46 : 60, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonRepeatBehavior(.enabled)
            .disabled(percent <= ScrollSpeed.range.lowerBound)
            .accessibilityLabel("Slower")

            Spacer()
            VStack(spacing: 1) {
                Text("\(percent)%")
                    .font(.system(size: 20, weight: .semibold))
                    .monospacedDigit()
                    .fixedSize()
                if !compact {
                    Text("about \(ScrollSpeed.wordsPerMinute(percent: percent)) words a minute")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            Spacer()

            Button {
                model.stepSpeed(1)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .semibold))
                    .frame(width: compact ? 46 : 60, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonRepeatBehavior(.enabled)
            .disabled(percent >= ScrollSpeed.range.upperBound)
            .accessibilityLabel("Faster")
        }
        .foregroundStyle(.white)
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.stroke))
    }
}

/// Back one line (hold: back to the top), play or pause, forward one line.
private struct Transport: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "backward.fill")
                .frame(width: 50, height: 50)
                .contentShape(Rectangle())
                .onTapGesture { model.moveLines(-1) }
                .onLongPressGesture(minimumDuration: 0.45) {
                    Haptics.thump()
                    model.restartFromTop()
                }
                .accessibilityLabel("Back one line")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(named: "Back to the top") { model.restartFromTop() }

            Button {
                model.togglePlay()
            } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 24))
                    .frame(width: 58, height: 50)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(model.isPlaying ? "Pause" : "Play")

            Image(systemName: "forward.fill")
                .frame(width: 50, height: 50)
                .contentShape(Rectangle())
                .onTapGesture { model.moveLines(1) }
                .accessibilityLabel("Forward one line")
                .accessibilityAddTraits(.isButton)
        }
        .font(.system(size: 19))
        .foregroundStyle(.white)
        .background(Capsule().fill(Theme.control))
        .overlay(Capsule().strokeBorder(Theme.stroke))
    }
}

struct PlayButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button {
            model.togglePlay()
        } label: {
            Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 26))
                .foregroundStyle(.white)
                .frame(width: 68, height: 68)
                .background(Circle().fill(Theme.control))
                .overlay(Circle().strokeBorder(Theme.stroke))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.isPlaying ? "Pause" : "Play")
    }
}

struct RecordButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button {
            model.recordTapped()
        } label: {
            ZStack {
                Circle()
                    .strokeBorder(.white, lineWidth: 4)
                    .frame(width: 68, height: 68)
                if model.isRecording || model.isStartingRecording || model.isStoppingRecording {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Theme.record)
                        .frame(width: 26, height: 26)
                } else if model.countdown != nil {
                    Image(systemName: "xmark")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(.white)
                } else {
                    Circle()
                        .fill(Theme.record)
                        .frame(width: 54, height: 54)
                }
            }
            .frame(width: 72, height: 72)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!model.canRecord)
        .opacity(model.canRecord ? 1 : 0.4)
        .accessibilityLabel(model.isRecording ? "Stop recording" : (model.countdown != nil ? "Cancel countdown" : "Record"))
    }
}

struct IconCircleButton: View {
    let systemName: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 46, height: 46)
                .background(Circle().fill(Theme.panel.opacity(0.92)))
                .overlay(Circle().strokeBorder(Theme.stroke))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

struct SquareIconButton: View {
    let systemName: String
    let label: String
    var active = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 60, height: 48)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(active ? Theme.accent : Theme.control))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.stroke))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
