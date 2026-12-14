import SwiftUI

/// The box you type or talk into.
struct Composer: View {
    let placeholder: String
    let sendLabel: String
    @Binding var text: String
    var lines: ClosedRange<Int> = 1...6
    var listenForSiri = false
    /// Hands the text to the Claude app instead of spending credits.
    let openInClaude: (String) -> Void
    let send: (String) -> Void

    @EnvironmentObject private var store: Store
    @ObservedObject private var launcher = Launcher.shared
    @StateObject private var dictation = Dictation()
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var focused: Bool

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(placeholder, text: $text, axis: .vertical)
                .lineLimit(lines)
                .focused($focused)
                .disabled(dictation.isRecording)

            if let error = dictation.error {
                Text(error).font(.footnote).foregroundStyle(.red)
            }

            HStack(spacing: 10) {
                Button {
                    focused = false
                    if dictation.isRecording { dictation.stop() } else { listen() }
                } label: {
                    Image(systemName: dictation.isRecording ? "stop.fill" : "mic.fill")
                        .frame(width: 20)
                }
                .accessibilityLabel(dictation.isRecording ? "Stop listening" : "Talk")
                .buttonStyle(PillStyle())

                if dictation.isRecording {
                    Image(systemName: "waveform")
                        .symbolEffect(.variableColor.iterative)
                        .foregroundStyle(Theme.accent)
                    Text("Listening").font(.footnote).foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                if !dictation.isRecording {
                    Button {
                        focused = false
                        openInClaude(trimmed)
                    } label: {
                        Label("Claude app", systemImage: "arrow.up.forward.app")
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .buttonStyle(PillStyle())
                    .disabled(trimmed.isEmpty)
                    .opacity(trimmed.isEmpty ? 0.4 : 1)
                }

                Button {
                    dictation.stop()
                    focused = false
                    send(trimmed)
                } label: {
                    HStack(spacing: 6) {
                        Text(sendLabel).lineLimit(1).fixedSize()
                        Image(systemName: "arrow.up")
                    }
                    .font(.subheadline.weight(.bold))
                    .padding(.horizontal, 16)
                    .frame(minHeight: 36)
                    .foregroundStyle(Theme.onAccent)
                    .background(Theme.accent, in: Capsule())
                }
                .disabled(trimmed.isEmpty || store.busy)
                .opacity(trimmed.isEmpty || store.busy ? 0.4 : 1)
            }
        }
        .card(padding: 14)
        .onChange(of: dictation.text) { _, heard in
            if dictation.isRecording { text = heard }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { dictation.stop() }
        }
        .onChange(of: launcher.dictate, initial: true) { _, wanted in
            guard wanted, listenForSiri else { return }
            launcher.dictate = false
            listen()
        }
        .onDisappear { dictation.stop() }
    }

    private func listen() {
        dictation.text = text
        Task { await dictation.start() }
    }
}
