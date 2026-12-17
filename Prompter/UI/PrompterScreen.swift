import SwiftUI

/// The one screen: script band from the very top (first line right under the front camera),
/// camera behind it when on, status and controls at the bottom. On iPad, glass mode replaces
/// all of it with the script alone.
struct PrompterScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var model = model
        Group {
            if model.glassActive {
                GlassView()
            } else {
                standardLayout
            }
        }
        .statusBarHidden(true)
        .animation(.spring(duration: 0.3), value: model.showTextSettings)
        .animation(.spring(duration: 0.3), value: model.panelCollapsed)
        .animation(.easeInOut(duration: 0.25), value: model.cameraOn)
        .sheet(isPresented: $model.showEditor) {
            ScriptEditorView(text: model.settings.script)
        }
        .fullScreenCover(item: $model.take, onDismiss: model.takeDismissed) { take in
            TakePreviewView(take: take)
        }
        .alert(
            model.alert?.title ?? "",
            isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } }),
            presenting: model.alert
        ) { alert in
            if alert.offersSettings {
                Button("Open Settings") { Permissions.openSettings() }
            }
            Button("OK", role: .cancel) {}
        } message: { alert in
            Text(alert.message)
        }
        .onChange(of: scenePhase) { _, phase in
            model.scenePhaseChanged(phase)
        }
        .onAppear { model.appeared() }
        #if DEBUG
        .task { await model.applyDebugLaunchOptions() }
        #endif
    }

    private var standardLayout: some View {
        GeometryReader { proxy in
            let landscape = proxy.size.width > proxy.size.height
            let safeTop = proxy.safeAreaInsets.top
            let screenHeight = proxy.size.height + safeTop + proxy.safeAreaInsets.bottom
            let share: CGFloat = landscape ? 0.52 : 0.60
            let bandMax = max(landscape ? 150 : 220, screenHeight * share)
            ZStack(alignment: .top) {
                background
                VStack(spacing: 0) {
                    // Starts at the top edge of the screen; the camera housing (Dynamic Island)
                    // decides where the first line can sit.
                    scriptBand(cameraClearance: safeTop)
                        .frame(minHeight: landscape ? 130 : 200, maxHeight: bandMax)
                        .layoutPriority(1)
                    Spacer(minLength: 6)
                    BottomControls(landscape: landscape)
                        .frame(maxWidth: Device.isPad ? 680 : .infinity)
                }
                .ignoresSafeArea(.container, edges: .top)
                if let value = model.countdown {
                    CountdownView(value: value)
                }
            }
            .overlay(alignment: landscape ? .bottomTrailing : .bottom) {
                if model.showTextSettings {
                    TextSettingsPanel(maxHeight: proxy.size.height - 8)
                        .frame(maxWidth: landscape || Device.isPad ? 460 : .infinity)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 4)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
    }

    @ViewBuilder
    private var background: some View {
        if model.cameraOn {
            ZStack {
                Color.black
                if !model.capture.cameraUnavailable {
                    CameraPreview(
                        capture: model.capture,
                        mirrored: model.settings.mirrorVideo,
                        configurationID: model.capture.configurationID
                    )
                }
            }
            .ignoresSafeArea()
            .transition(.opacity)
        } else {
            Theme.background
                .ignoresSafeArea()
        }
    }

    private func scriptBand(cameraClearance: CGFloat) -> some View {
        PrompterTextView(engine: model.engine, cameraClearance: cameraClearance, onTap: model.textTapped)
            .background(model.cameraOn ? Color.black.opacity(0.45) : Theme.band)
            .overlay(alignment: .bottom) {
                if model.isPaused {
                    Text("Paused · tap the text to continue")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(.black.opacity(0.65)))
                        .padding(.bottom, 10)
                        .allowsHitTesting(false)
                }
            }
    }
}

private struct BottomControls: View {
    @Environment(AppModel.self) private var model
    let landscape: Bool

    var body: some View {
        VStack(spacing: 10) {
            statusRow
            if landscape {
                landscapeControls
            } else {
                portraitControls
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
        .opacity(model.showTextSettings ? 0 : 1)
        .allowsHitTesting(!model.showTextSettings)
    }

    /// Edit on the left, collapse on the right, timer / level / microphone in the middle.
    /// Lives down here so the script can take the top of the screen, next to the camera.
    private var statusRow: some View {
        ZStack {
            if model.cameraOn {
                if model.capture.cameraUnavailable {
                    Label("Camera unavailable", systemImage: "video.slash")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.5))
                } else {
                    RecordingHUD(horizontal: landscape)
                }
            }
            if !model.isBusy {
                HStack {
                    IconCircleButton(systemName: "square.and.pencil", label: "Edit script") {
                        model.showEditor = true
                    }
                    Spacer()
                    collapseButton
                }
            }
        }
        .frame(minHeight: 46)
    }

    private var collapseButton: some View {
        IconCircleButton(
            systemName: model.panelCollapsed ? "chevron.up" : "chevron.down",
            label: model.panelCollapsed ? "Show controls" : "Hide controls"
        ) {
            model.panelCollapsed.toggle()
        }
    }

    /// Landscape leaves little height: the panel is a single row.
    private var landscapeControls: some View {
        HStack(spacing: 10) {
            if model.isBusy || model.panelCollapsed {
                Spacer()
                if model.cameraOn || model.isBusy { RecordButton() } else { PlayButton() }
                Spacer()
            } else {
                ControlPanel(landscape: true)
            }
        }
    }

    @ViewBuilder
    private var portraitControls: some View {
        if model.isBusy {
            RecordButton()
                .padding(.bottom, 10)
        } else if model.panelCollapsed {
            Group {
                if model.cameraOn { RecordButton() } else { PlayButton() }
            }
            .padding(.bottom, 10)
        } else {
            ControlPanel()
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

private struct CountdownView: View {
    let value: Int

    var body: some View {
        ZStack {
            Color.black.opacity(0.22)
                .ignoresSafeArea()
            Text("\(value)")
                .font(.system(size: 150, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.5), radius: 18)
                .id(value)
                .transition(.asymmetric(
                    insertion: .scale(scale: 1.5).combined(with: .opacity),
                    removal: .scale(scale: 0.7).combined(with: .opacity)
                ))
        }
        .animation(.spring(duration: 0.35), value: value)
        .allowsHitTesting(false)
        .accessibilityLabel("Recording in \(value)")
    }
}
