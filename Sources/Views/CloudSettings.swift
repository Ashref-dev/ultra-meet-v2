import SwiftUI

/// The Superwhisper account behind ElevenLabs Scribe and the cloud language models.
struct CloudSettings: View {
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
        VStack(alignment: .leading, spacing: 0) {
            SettingsSection(title: "Superwhisper account", footer: "Your license key, signature and request ID stay in your macOS Keychain and go only to api.superwhisper.com. Nothing is sent until you use a cloud model.") {
                if connected {
                    SettingsRow(title: "Connected", detail: "Credentials saved in Keychain.") {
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
                    SettingsRow(title: "Import from swpipe", detail: swpipeAvailable ? "Uses the credentials in ~/.config/swpipe/direct.json." : "No swpipe credentials on this Mac. Enter them below.") {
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
            SettingsSection(title: "Use it for", footer: "Audio is uploaded only for meetings transcribed with ElevenLabs Scribe. AI notes send text only.") {
                SettingsRow(title: "Transcription", detail: "ElevenLabs Scribe v2 · mixed languages · tells voices apart") {
                    choice(inUse: state.preferences.model == .scribe) { state.preferences.model = .scribe }
                }
                RowDivider()
                SettingsRow(title: "AI notes", detail: "\(state.preferences.superwhisperModelName) · your template and the transcript, as text") {
                    choice(inUse: state.preferences.analysisProvider == .superwhisper) { state.preferences.analysisProvider = .superwhisper }
                }
            }
        }
        .onAppear { swpipeAvailable = FileManager.default.fileExists(atPath: SuperwhisperCredentials.swpipeFile.path) }
    }
    @ViewBuilder func choice(inUse: Bool, use: @escaping () -> Void) -> some View {
        if inUse { MonoLabel("In use", color: Theme.orangeText) }
        else { Button("Use", action: use).buttonStyle(ControlStyle(compact: true)).disabled(!connected || state.engine.busy) }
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
