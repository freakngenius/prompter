import SwiftUI
import UniformTypeIdentifiers

/// Edit, paste or import the script. Changes apply on Done; Cancel keeps the old script.
struct ScriptEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft: String
    @State private var importing = false
    @State private var importError: String?

    init(text: String) {
        _draft = State(initialValue: text)
    }

    private var stats: String {
        let words = Tokenizer.wordCount(Tokenizer.tokenize(draft))
        return "\(words) words · about \(TimeFormat.short(ReadingEstimate.seconds(words: words)))"
    }

    var body: some View {
        NavigationStack {
            TextEditor(text: $draft)
                .font(.system(size: 19))
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 12)
                .background(Theme.band)
                .navigationTitle("Script")
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(Theme.panel, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
                // A plain bar, not a toolbar: iOS 26 turns toolbar text into glass buttons.
                .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            model.updateScript(draft)
                            dismiss()
                        }
                        .fontWeight(.semibold)
                    }
                }
                .fileImporter(isPresented: $importing, allowedContentTypes: ScriptEditorView.importTypes) { result in
                    switch result {
                    case .success(let url):
                        do {
                            draft = try ScriptImport.read(url)
                        } catch {
                            importError = error.localizedDescription
                        }
                    case .failure(let error):
                        importError = error.localizedDescription
                    }
                }
                .alert(
                    "Couldn't import",
                    isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })
                ) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(importError ?? "")
                }
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            Text(stats)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.55))
                .monospacedDigit()
            HStack(spacing: 10) {
                // PasteButton reads the clipboard without the "Allow Paste" prompt. It replaces the draft.
                PasteButton(payloadType: String.self) { strings in
                    let pasted = strings.joined(separator: "\n")
                    Task { @MainActor in draft = pasted }
                }
                .labelStyle(.titleAndIcon)
                .buttonBorderShape(.capsule)
                .tint(Theme.accent)
                Button {
                    importing = true
                } label: {
                    Label("Import", systemImage: "doc.badge.plus")
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .tint(.white)
                Spacer()
                Button(role: .destructive) {
                    draft = ""
                } label: {
                    Label("Clear", systemImage: "trash")
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity)
        .background(Theme.panel.ignoresSafeArea(edges: .bottom))
    }

    static let importTypes: [UTType] = [
        .plainText,
        .utf8PlainText,
        .text,
        .rtf,
        UTType(filenameExtension: "md", conformingTo: .plainText) ?? .plainText,
    ]
}
