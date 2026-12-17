import SwiftUI

/// iPad lying flat under a beam-splitter glass. Black, script only, flipped for the
/// reflection: every lit pixel shows in the glass, so nothing else is drawn, apart from a dim
/// line when the Mac remote needs the user (Allow, Local Network) or a paired Mac is missing.
/// A tap plays and pauses; two fingers, two taps leave glass mode.
struct GlassView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let settings = model.settings
        ZStack {
            Color.black
            PrompterTextView(
                engine: model.engine,
                readingLineFraction: 1.0 / 3.0,
                horizontalInset: 48,
                textBox: settings.glassBox,
                flip: Flip(horizontal: settings.flipHorizontal, vertical: settings.flipVertical),
                onTap: model.textTapped,
                onTwoFingerDoubleTap: { model.setGlassMode(false) }
            )
            if let note = model.remote?.glassNote {
                // Flipped like the text, so it reads the right way round in the glass.
                GlassNote(text: note)
                    .scaleEffect(x: settings.flipHorizontal ? -1 : 1, y: settings.flipVertical ? -1 : 1)
                    .allowsHitTesting(false)
            }
        }
        .ignoresSafeArea()
        .persistentSystemOverlays(.hidden)
    }
}

private struct GlassNote: View {
    let text: String

    var body: some View {
        VStack {
            Spacer()
            // A full-width black band to the edge, so no script line shows beside or under it.
            Text(text)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.white.opacity(0.45))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 48)
                .padding(.top, 16)
                .padding(.bottom, 36)
                .frame(maxWidth: .infinity)
                .background(Color.black)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
