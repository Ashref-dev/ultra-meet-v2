import SwiftUI

/// The two ways Ultra Transcribe runs, side by side, and the Superwhisper account behind the cloud mode.
struct ModeSettings: View {
    @ObservedObject var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var mode: AppMode { state.preferences.mode }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSection(title: "Mode", footer: mode == .local
                            ? "Recordings are transcribed on this Mac. Only the transcript text goes to OpenRouter, and only when you analyze a meeting."
                            : "Meetings are transcribed by ElevenLabs Scribe and analyzed by your Superwhisper plan, through your Superwhisper account.") {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(AppMode.allCases) { option in
                        ModeCard(mode: option, selected: mode == option, needsAccount: option == .superwhisper && !state.preferences.cloudConnected) {
                            withAnimation(reduceMotion ? nil : Theme.selection) { state.preferences.mode = option }
                        }
                    }
                }
                .padding(10)
            }
            if mode == .superwhisper || state.preferences.cloudConnected {
                SuperwhisperAccount(state: state)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
            if mode == .superwhisper {
                SettingsSection(title: "What Superwhisper mode uses", footer: "This mode talks to Superwhisper’s API the way its own app does. Superwhisper can change that API; if transcription fails, Settings → Transcription can fall back to a local model.") {
                    fact("key", "Your Superwhisper credentials", "License key, signature and request ID, kept in your Keychain (tn.achraf.ultratranscribe, superwhisper). Read only when a meeting is transcribed or analyzed.")
                    RowDivider()
                    fact("waveform", "Meeting audio, after you stop", "Each track is compressed and uploaded to api.superwhisper.com for ElevenLabs Scribe v2.")
                    RowDivider()
                    fact("text.alignleft", "Transcript text, when notes are written", "With your template, typed notes and People names, to the language model you chose in AI Analysis.")
                    RowDivider()
                    fact("lock", "Never sent", "Voiceprints, your OpenRouter and Ask keys, and anything recorded in Local mode.")
                }
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : Theme.selection, value: mode)
        .animation(reduceMotion ? nil : Theme.selection, value: state.preferences.cloudConnected)
    }
    func fact(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.orange).frame(width: 18).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13))
                Text(detail).font(.system(size: 11.5)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }
}

/// One mode as a selectable tile: what transcribes, what writes notes, and what leaves the Mac.
private struct ModeCard: View {
    let mode: AppMode
    let selected: Bool
    let needsAccount: Bool
    let choose: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var facts: [(String, String)] {
        mode == .local
            ? [("Speech", "Qwen3-ASR or another model on this Mac"), ("AI notes", "OpenRouter, with your key"), ("Leaves your Mac", "Transcript text, when you analyze")]
            : [("Speech", "ElevenLabs Scribe v2"), ("AI notes", "Sonnet, Haiku, GPT, Gemini from your plan"), ("Leaves your Mac", "Audio after Stop, and transcript text")]
    }
    var body: some View {
        Button(action: choose) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    Image(systemName: mode == .local ? "laptopcomputer" : "cloud")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(selected ? .white : Theme.orange)
                        .frame(width: 32, height: 32)
                        .background(selected ? Theme.orange : Theme.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
                    Spacer()
                    ZStack {
                        Circle().strokeBorder(selected ? Theme.orange : Theme.secondary.opacity(0.35), lineWidth: 1.5)
                        if selected {
                            Image(systemName: "checkmark").font(.system(size: 8, weight: .heavy)).foregroundStyle(.white)
                                .frame(width: 16, height: 16).background(Theme.orange, in: Circle())
                                .transition(reduceMotion ? .identity : .scale.combined(with: .opacity))
                        }
                    }
                    .frame(width: 16, height: 16)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(mode.title).font(.system(size: 14, weight: .semibold)).tracking(-0.2)
                    Text(mode == .local ? "Private by default. Works offline." : "Best accuracy, with your Superwhisper plan.")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
                }
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(facts, id: \.0) { fact in
                        VStack(alignment: .leading, spacing: 2) {
                            MonoLabel(fact.0)
                            Text(fact.1).font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if needsAccount {
                    Label("Needs your Superwhisper account", systemImage: "person.crop.circle.badge.exclamationmark")
                        .font(.system(size: 11)).foregroundStyle(Theme.orangeText)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Theme.selectionFill : Theme.background.opacity(hovering ? 1 : 0.55), in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(selected ? Theme.orange.opacity(0.7) : Theme.line, lineWidth: selected ? 1.5 : 1))
            .shadow(color: Theme.controlShadow.opacity(hovering && !selected ? 1 : 0), radius: 8, y: 2)
            .offset(y: hovering && !selected && !reduceMotion ? -1 : 0)
            .contentShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : Theme.feedback, value: hovering)
        .accessibilityLabel(mode.title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Connect, test and disconnect the Superwhisper account. Credentials are checked before they are saved.
struct SuperwhisperAccount: View {
    @ObservedObject var state: AppState
    enum Status: Equatable { case idle, checking, valid(String), invalid(String) }
    @State private var status = Status.idle
    @State private var license = ""
    @State private var signature = ""
    @State private var requestID = ""
    @State private var swpipeAvailable = false
    var connected: Bool { state.preferences.cloudConnected }
    var entered: SuperwhisperCredentials { SuperwhisperCredentials(license: license, signature: signature, requestID: requestID) }
    var body: some View {
        SettingsSection(title: "Superwhisper account", footer: connected ? nil : "Paste the three values from your Superwhisper app, or import them from the swpipe command-line tool. They are checked with Superwhisper before they are saved.") {
            if connected {
                SettingsRow(title: "Connected", detail: "Credentials saved in your Keychain.") {
                    HStack(spacing: 6) {
                        Button(status == .checking ? "Checking" : "Test") { test(nil) }.buttonStyle(ControlStyle(compact: true)).disabled(status == .checking)
                        Button("Disconnect", role: .destructive) { disconnect() }.buttonStyle(ControlStyle(kind: .quiet, compact: true))
                    }
                }
                if status != .idle {
                    RowDivider()
                    statusLine.padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                }
            } else {
                SettingsRow(title: "Import from swpipe", detail: swpipeAvailable ? "Uses ~/.config/swpipe/direct.json on this Mac." : "No swpipe credentials on this Mac.") {
                    Button("Import") { importSwpipe() }.buttonStyle(ControlStyle(kind: .primary, compact: true)).disabled(!swpipeAvailable || status == .checking)
                }
                RowDivider()
                field("License key", text: $license, prompt: "UUID")
                RowDivider()
                field("Signature", text: $signature, prompt: "64 hex characters")
                RowDivider()
                field("Request ID", text: $requestID, prompt: "UUID")
                RowDivider()
                HStack(spacing: 8) {
                    statusLine
                    Spacer()
                    Button(status == .checking ? "Checking" : "Save & Test") { test(entered) }
                        .buttonStyle(ControlStyle(compact: true)).disabled(!entered.isComplete || status == .checking)
                }
                .padding(.leading, 12).padding(.trailing, 8).frame(minHeight: 40)
            }
        }
        .onAppear { swpipeAvailable = FileManager.default.fileExists(atPath: SuperwhisperCredentials.swpipeFile.path) }
    }
    func field(_ title: String, text: Binding<String>, prompt: String) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 13)).frame(width: 92, alignment: .leading)
            SecureField("", text: text, prompt: Text(prompt))
                .textFieldStyle(.plain).font(.system(size: 12.5, design: .monospaced)).focusEffectDisabled()
                .onSubmit { if entered.isComplete { test(entered) } }
        }
        .padding(.horizontal, 12).frame(minHeight: 40)
    }
    @ViewBuilder var statusLine: some View {
        switch status {
        case .idle: Text(connected ? "" : "Not connected").font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
        case .checking: HStack(spacing: 6) { DotProgress(value: nil, dots: 10).frame(width: 50, height: 5); Text("Checking with Superwhisper…").font(.system(size: 11.5)).foregroundStyle(Theme.secondary) }
        case .valid(let detail): Label(detail, systemImage: "checkmark.circle.fill").font(.system(size: 11.5)).foregroundStyle(Theme.youText).lineLimit(1)
        case .invalid(let message): Label(message, systemImage: "xmark.circle.fill").font(.system(size: 11.5)).foregroundStyle(Theme.destructive).lineLimit(2)
        }
    }
    func importSwpipe() {
        do { test(try SuperwhisperCredentials.importSwpipe()) }
        catch { status = .invalid(error.localizedDescription) }
    }
    /// Checks credentials by listing the account's language models; new ones are saved only when that works.
    func test(_ candidate: SuperwhisperCredentials?) {
        guard let credentials = candidate?.trimmed ?? state.readCloud() else {
            status = .invalid("No credentials found in Keychain. Disconnect and connect again.")
            return
        }
        status = .checking
        Task {
            do {
                let models = try await Superwhisper.catalog(credentials)
                if candidate != nil {
                    try state.saveCloud(credentials)
                    license = ""; signature = ""; requestID = ""
                    if state.analysisFailure?.message.contains("Superwhisper") == true { state.analysisFailure = nil }
                }
                status = .valid("Valid · \(models.count) language models available")
            } catch { status = .invalid(error.localizedDescription) }
        }
    }
    func disconnect() {
        do { try state.saveCloud(nil); status = .idle }
        catch { status = .invalid(error.localizedDescription) }
    }
}
