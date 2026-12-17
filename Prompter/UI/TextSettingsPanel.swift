import SwiftUI

/// Typeface (Open Sans), size (16–50, iPad 16–120), glass mode and the Mac remote's status
/// on iPad, alignment, camera mirroring. Changes show live above.
struct TextSettingsPanel: View {
    @Environment(AppModel.self) private var model
    /// Landscape is shorter than the panel; past this height it scrolls.
    var maxHeight: CGFloat = .infinity

    var body: some View {
        ViewThatFits(in: .vertical) {
            panel
            ScrollView { panel }
                .frame(maxHeight: maxHeight)
                .scrollIndicators(.hidden)
                .clipShape(RoundedRectangle(cornerRadius: 36, style: .continuous))
        }
    }

    private var panel: some View {
        let settings = model.settings
        return VStack(spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 46, height: 46)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.control))
                Text("Settings")
                    .font(.system(size: 20, weight: .semibold))
                Spacer()
                Button {
                    model.showTextSettings = false
                } label: {
                    Image(systemName: "checkmark")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 56, height: 46)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.accent.opacity(0.35)))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.accent))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Done")
            }

            SettingsCard {
                HStack {
                    Label("Typeface", systemImage: "textformat")
                        .foregroundStyle(.white.opacity(0.7))
                    Spacer()
                    Text(Fonts.hasOpenSans ? "Open Sans" : "System")
                        .font(.system(size: 17, weight: .semibold))
                }
            }

            SettingsCard {
                VStack(spacing: 10) {
                    HStack {
                        Label("Font size", systemImage: "textformat.size")
                            .foregroundStyle(.white.opacity(0.7))
                        Spacer()
                        Text("\(Int(settings.fontSize))")
                            .font(.system(size: 22, weight: .semibold))
                            .monospacedDigit()
                    }
                    Slider(
                        value: Binding(get: { settings.fontSize }, set: { model.setFontSize($0) }),
                        in: AppSettings.fontSizeRange
                    ) {
                        Text("Font size")
                    } minimumValueLabel: {
                        Text("A").font(.system(size: 13))
                    } maximumValueLabel: {
                        Text("A").font(.system(size: 21))
                    }
                    .tint(Theme.accent)
                }
            }

            if Device.isPad {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle(isOn: Binding(get: { settings.glassMode }, set: { model.setGlassMode($0) })) {
                            Label("Glass mode", systemImage: "rectangle.on.rectangle.angled")
                                .foregroundStyle(.white.opacity(0.7))
                        }
                        Text("Black screen with only the script, for an iPad lying under teleprompter glass. Two fingers, two taps to leave it.")
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.55))
                        Toggle(isOn: Binding(
                            get: { settings.flipHorizontal },
                            set: { model.setFlip(horizontal: $0, vertical: settings.flipVertical) }
                        )) {
                            Label("Flip left to right", systemImage: "arrow.left.and.right")
                                .foregroundStyle(.white.opacity(0.7))
                        }
                        Toggle(isOn: Binding(
                            get: { settings.flipVertical },
                            set: { model.setFlip(horizontal: settings.flipHorizontal, vertical: $0) }
                        )) {
                            Label("Flip upside down", systemImage: "arrow.up.and.down")
                                .foregroundStyle(.white.opacity(0.7))
                        }
                    }
                    .tint(Theme.accent)
                }
            }

            if let remote = model.remote {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Label("Mac remote", systemImage: "laptopcomputer")
                                .foregroundStyle(.white.opacity(0.7))
                            Spacer(minLength: 8)
                            Text(remote.phase.summary)
                                .font(.footnote)
                                .foregroundStyle(.white.opacity(0.55))
                                .multilineTextAlignment(.trailing)
                        }
                        // Once paired the iPad ignores other Macs; this is the way to switch.
                        if remote.hasPaired {
                            Button(role: .destructive) {
                                remote.forgetPairedMacs()
                            } label: {
                                Text("Forget the paired Mac")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity, minHeight: 40)
                                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.control))
                                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.stroke))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            SettingsCard {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Text alignment", systemImage: "text.alignleft")
                        .foregroundStyle(.white.opacity(0.7))
                    HStack(spacing: 10) {
                        ForEach(TextAlign.allCases) { alignment in
                            let selected = settings.alignment == alignment
                            Button {
                                model.setAlignment(alignment)
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: alignment.symbol)
                                        .font(.system(size: 18, weight: .semibold))
                                    Text(alignment.title)
                                        .font(.system(size: 13, weight: .medium))
                                }
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: 54)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(selected ? Theme.accent.opacity(0.35) : Theme.control))
                                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(selected ? Theme.accent : Theme.stroke))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
            }

            SettingsCard {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Video", systemImage: "film")
                        .foregroundStyle(.white.opacity(0.7))
                    HStack(spacing: 10) {
                        ForEach(VideoQuality.allCases) { quality in
                            let selected = settings.videoQuality == quality
                            Button {
                                model.setVideoQuality(quality)
                            } label: {
                                Text(quality.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(selected ? Theme.accent.opacity(0.35) : Theme.control))
                                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(selected ? Theme.accent : Theme.stroke))
                            }
                            .buttonStyle(.plain)
                            .disabled(model.isBusy)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    Text(settings.videoQuality.detail)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.55))
                }
            }

            SettingsCard {
                Toggle(isOn: Binding(get: { settings.mirrorVideo }, set: { model.setMirror($0) })) {
                    Label("Mirror camera", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                        .foregroundStyle(.white.opacity(0.7))
                }
                .tint(Theme.accent)
            }
        }
        .foregroundStyle(.white)
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 36, style: .continuous).fill(Theme.panel.opacity(0.97)))
        .overlay(RoundedRectangle(cornerRadius: 36, style: .continuous).strokeBorder(Theme.stroke))
    }
}

private struct SettingsCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.inner))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.stroke))
    }
}
