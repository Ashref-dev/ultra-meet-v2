import AppKit
import AVFoundation
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @ObservedObject var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 208)
                .floatingSidebar(Theme.background)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(spacing: 8) {
                        Image(systemName: state.settingsPane.symbol)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(Theme.orange)
                            .frame(width: 24)
                        Text(state.settingsPane.title)
                            .font(.system(size: 20, weight: .semibold))
                    }
                    Group {
                        switch state.settingsPane {
                        case .general: GeneralSettings(state: state)
                        case .recording: RecordingSettings(state: state)
                        case .transcription: TranscriptionSettings(state: state)
                        case .mode: ModeSettings(state: state)
                        case .analysis: AnalysisSettings(state: state)
                        case .people: PeopleSettings(state: state)
                        case .ask: AskSettings(state: state)
                        case .integrations: IntegrationsSettings(state: state)
                        case .storage: StorageSettings(state: state)
                        case .credits: CreditsSettings(state: state)
                        }
                    }
                }
                .id(state.settingsPane)
                .transition(reduceMotion ? .identity : .opacity.animation(Theme.feedback))
                .frame(maxWidth: 540)
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .top)
                .thinScrollbars()
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .frame(minWidth: 720, minHeight: 520)
        .onChange(of: state.preferences) { _, _ in state.savePreferences() }
    }
    var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                LogoMark(size: 13)
                Text("Settings").font(.system(size: 13, weight: .semibold))
            }
            .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 12)
            ForEach(SettingsPane.allCases) { pane in
                Button { withAnimation(reduceMotion ? nil : Theme.selection) { state.settingsPane = pane } } label: {
                    HStack(spacing: 8) {
                        Image(systemName: pane.symbol).font(.system(size: 12, weight: .medium))
                            .foregroundStyle(state.settingsPane == pane ? Theme.orange : Theme.secondary).frame(width: 18)
                        Text(pane.title).font(.system(size: 13, weight: state.settingsPane == pane ? .semibold : .regular))
                        Spacer()
                    }
                    .padding(.horizontal, 8).frame(height: Theme.controlHeight)
                }
                .buttonStyle(RowStyle(selected: state.settingsPane == pane))
                .accessibilityAddTraits(state.settingsPane == pane ? .isSelected : [])
            }
            Spacer()
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
    }
}

// MARK: Building blocks

/// Titled card of rows with an optional footnote.
struct SettingsSection<Content: View>: View {
    let title: String
    var footer: String?
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            MonoLabel(title).padding(.leading, 4)
            VStack(spacing: 0) { content }.card()
            if let footer {
                Text(footer).font(.system(size: 11.5)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
            }
        }
        .padding(.bottom, 24)
    }
}

/// Label on the left, control on the right; dividers are added by the caller.
struct SettingsRow<Accessory: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder let accessory: Accessory
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13))
                if let detail { Text(detail).font(.system(size: 11.5)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 8)
            accessory
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(minHeight: 40)
    }
}

/// A whole row that toggles, with the shared switch.
struct SettingsToggle: View {
    let title: String
    var detail: String?
    @Binding var isOn: Bool
    var body: some View {
        Button { isOn.toggle() } label: {
            SettingsRow(title: title, detail: detail) { SwitchKnob(isOn: isOn) }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

struct RowDivider: View {
    var body: some View { Divider().padding(.leading, 12) }
}

private func openURL(_ string: String) { if let url = URL(string: string) { NSWorkspace.shared.open(url) } }

// MARK: Panes

struct GeneralSettings: View {
    @ObservedObject var state: AppState
    static let shortcuts: [(String, [String])] = [
        ("Start or stop from any app", GlobalHotKey.keys), ("Start recording", ["⌘", "N"]), ("Pause or resume", ["⌘", "⇧", "P"]), ("Stop and transcribe", ["⌘", "⇧", "S"]),
        ("Meeting library", ["⌘", "L"]), ("Search meetings", ["⌘", "F"]), ("Previous or next meeting", ["↑", "↓"]), ("Move meeting to Trash", ["⌫"]), ("Play or pause a meeting", ["Space"]), ("Transcript, AI notes, My notes", ["⌘", "1–3"]), ("Ask your meetings", ["⌘", "K"]),
        ("Copy the open tab", ["⌘", "⇧", "C"]), ("Export", ["⌘", "⇧", "E"]), ("Toggle sidebar", ["⌃", "⌘", "S"]), ("Import audio", ["⌘", "O"]), ("Settings", ["⌘", ","])
    ]
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSection(title: "App") {
                SettingsRow(title: "Appearance") {
                    Segmented(options: [("system", "System"), ("light", "Light"), ("dark", "Dark")], selection: $state.preferences.appearance)
                }
                RowDivider()
                SettingsToggle(title: "Open at login", detail: "Starts quietly in the menu bar.", isOn: Binding(get: { state.preferences.launchAtLogin }, set: { state.setLogin($0) }))
                RowDivider()
                SettingsToggle(title: "Notify when a transcript is ready", detail: "Only while you’re in another app.", isOn: Binding(get: { state.preferences.notifyWhenReady }, set: { on in
                    state.preferences.notifyWhenReady = on
                    if on { Task { await Notifier.requestPermission() } }
                }))
                if SMAppService.mainApp.status == .requiresApproval {
                    RowDivider()
                    SettingsRow(title: "Needs your approval", detail: "macOS asks before apps open at login.") {
                        Button("Login Items…") { SMAppService.openSystemSettingsLoginItems() }.buttonStyle(ControlStyle(compact: true))
                    }
                }
            }
            SettingsSection(title: "Privacy", footer: "Turn this off to take screenshots of Ultra Transcribe or show it in a screen share.") {
                SettingsToggle(title: "Hide from screen sharing", detail: "Keeps the recorder, library and settings out of screen shares, recordings and screenshots.", isOn: $state.preferences.hideFromScreenSharing)
            }
            SettingsSection(title: "Keyboard", footer: "Left-click the menu bar icon for the recorder, right-click for quick actions.") {
                SettingsToggle(title: "Start or stop from any app", detail: "Control-Option-Command-R works even when Ultra Transcribe is in the background.", isOn: $state.preferences.globalShortcut)
                RowDivider()
                ForEach(Array(Self.shortcuts.enumerated()), id: \.offset) { index, shortcut in
                    if index > 0 { RowDivider() }
                    SettingsRow(title: shortcut.0) { KeyCaps(keys: shortcut.1) }
                }
            }
            SettingsSection(title: "Setup") {
                SettingsRow(title: "First-run setup", detail: "Permissions, speech model, languages and AI notes, step by step.") {
                    Button("Run Again…") { state.showSetup() }.buttonStyle(ControlStyle(compact: true))
                }
            }
        }
        .onAppear { state.refreshLoginStatus() }
    }
}

struct RecordingSettings: View {
    @ObservedObject var state: AppState
    var microphonePermission: String {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return "Allowed"
        case .denied, .restricted: return "Not allowed"
        default: return "Asks on first recording"
        }
    }
    @StateObject private var devices = InputDevices()
    var chosen: AudioDevice? { devices.inputs.first { $0.uid == state.preferences.microphone } }
    var automatic: AudioDevice? { devices.recording(preferred: nil) }
    var recording: AudioDevice? { devices.recording(preferred: state.preferences.microphone) }
    var microphoneTitle: String {
        if let chosen { return chosen.name }
        return automatic.map { "Automatic (\($0.name))" } ?? "No microphone"
    }
    var microphoneNote: String? {
        let notes = [state.preferences.microphone != nil && chosen == nil ? "Chosen microphone not connected." : nil,
                     recording?.isBluetooth == true ? "Bluetooth: your headset plays in call quality while you record." : nil].compactMap { $0 }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }
    var channelCount: Int { recording.flatMap { devices.channels[$0.uid] } ?? 0 }
    /// The recorder applies a channel only to a chosen microphone; an automatic one records its first input.
    var channel: Int {
        guard chosen != nil, let channel = state.preferences.microphoneChannel, channel < channelCount else { return 0 }
        return channel
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSection(title: "Record by default", footer: "Separate tracks let transcripts and AI notes tell who said what. Headphones keep colleagues out of your microphone.") {
                SourcePicker(state: state).padding(12)
            }
            SettingsSection(title: "Calls", footer: "Ultra Transcribe watches which apps use the microphone, without polling, so it costs nothing while idle. It never records on its own.") {
                SettingsToggle(title: "Offer to record calls", detail: "A notification when Slack, Zoom, Teams, FaceTime or a browser call starts using the microphone.", isOn: Binding(get: { state.preferences.detectCalls }, set: { on in
                    state.preferences.detectCalls = on
                    if on { Task { await Notifier.requestPermission() } }
                }))
                RowDivider()
                SettingsToggle(title: "Stop when the call ends", detail: "Stops a few seconds after the call app hangs up, or after 15 minutes of silence. A notification lets you keep recording.", isOn: $state.preferences.stopWhenCallEnds)
            }
            SettingsSection(title: "Microphone", footer: "Automatic avoids Bluetooth headsets, whose microphone switches them to muffled call quality, and uses another microphone when one is connected.") {
                SettingsRow(title: "Records You", detail: microphoneNote) {
                    Menu {
                        Button { choose(nil) } label: { choice(automatic.map { "Automatic (\($0.name))" } ?? "Automatic", on: state.preferences.microphone == nil) }
                        Divider()
                        ForEach(devices.inputs) { device in
                            Button { choose(device.uid) } label: { choice(device.isBluetooth ? "\(device.name) (call quality)" : device.name, on: state.preferences.microphone == device.uid) }
                        }
                    } label: { menuLabel(microphoneTitle, symbol: "mic") }
                    .menuStyle(.button).buttonStyle(ControlStyle(compact: true)).menuIndicator(.hidden).fixedSize()
                    .help("Microphone that records you: \(microphoneTitle)")
                }
                if channelCount > 1 {
                    RowDivider()
                    SettingsRow(title: "Input channel") {
                        Menu {
                            ForEach(0..<channelCount, id: \.self) { index in
                                Button { chooseChannel(index) } label: { choice("Input \(index + 1)", on: index == channel) }
                            }
                        } label: { menuLabel("Input \(channel + 1)") }
                        .menuStyle(.button).buttonStyle(ControlStyle(compact: true)).menuIndicator(.hidden).fixedSize()
                        .help("The input of \(recording?.name ?? "the microphone") that records you")
                    }
                }
            }
            SettingsSection(title: "Permissions") {
                SettingsRow(title: "Microphone", detail: microphonePermission) {
                    Button("Open…") { openURL("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") }.buttonStyle(ControlStyle(compact: true))
                }
                RowDivider()
                SettingsRow(title: "Mac audio", detail: "System Audio Recording Only. Screen recording is never needed.") {
                    Button("Open…") { openURL("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") }.buttonStyle(ControlStyle(compact: true))
                }
            }
        }
        .modifier(FollowsDevices(devices: devices))
    }
    func choose(_ uid: String?) {
        // Inputs differ between devices, so another microphone starts from its first input.
        if uid != state.preferences.microphone { state.preferences.microphoneChannel = nil }
        state.preferences.microphone = uid
    }
    /// An input belongs to a device, so choosing one for the automatic microphone also chooses that microphone.
    func chooseChannel(_ index: Int) {
        state.preferences.microphone = recording?.uid
        state.preferences.microphoneChannel = index
    }
    func menuLabel(_ title: String, symbol: String? = nil) -> some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).font(.system(size: 10)) }
            // Long device names shorten in the middle, keeping the end that tells similar names apart.
            Text(title).lineLimit(1).truncationMode(.middle).frame(maxWidth: 220)
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).opacity(0.6)
        }
    }
}

@ViewBuilder private func choice(_ title: String, on: Bool) -> some View {
    if on { Label(title, systemImage: "checkmark") } else { Text(title) }
}

struct TranscriptionSettings: View {
    @ObservedObject var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let memory = ProcessInfo.processInfo.physicalMemory
    var cloud: Bool { state.preferences.mode == .superwhisper }
    var localFooter: String { "Local models run on this Mac (\(Int((Double(memory) / 1_073_741_824).rounded())) GB memory), and memory is used only while transcribing. Times and memory are measured on a one-minute meeting, loading included." }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if cloud {
                SettingsSection(title: "Speech model", footer: "Superwhisper mode. Each meeting’s audio is compressed and uploaded after you stop. Switch modes in Settings → Mode.") {
                    SettingsRow(title: ASRModel.scribe.name, detail: "ElevenLabs via Superwhisper · mixed languages · about 3 s per minute") {
                        if state.preferences.cloudConnected { MonoLabel("Connected", color: Theme.youText) }
                        else { Button("Connect") { state.settingsPane = .mode }.buttonStyle(ControlStyle(kind: .primary, compact: true)) }
                    }
                }
                SettingsSection(title: "If Superwhisper can’t transcribe", footer: localFooter) {
                    SettingsToggle(title: "Use a local model instead", detail: fallbackDetail, isOn: $state.preferences.fallbackToLocal)
                    RowDivider()
                    MonoLabel("Local model").frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 4)
                    SpeechModelList(state: state, showsSections: false)
                }
            } else {
                SettingsSection(title: "Speech model", footer: localFooter) {
                    SpeechModelList(state: state)
                }
                SettingsSection(title: "While recording") {
                    SettingsToggle(title: "Transcribe while recording", detail: "The transcript is ready seconds after you stop, and you can follow it live. Keeps the speech model in memory during meetings.", isOn: $state.preferences.liveTranscription)
                }
            }
            SettingsSection(title: "Languages spoken", footer: LanguageChips.summary(state.preferences)) {
                LanguageChips(state: state).padding(12)
            }
            SettingsSection(title: "Names and terms", footer: cloud
                            ? "Comma-separated names, products and jargon. Scribe can’t take a word list through Superwhisper, so these fix spellings after transcription and guide AI notes."
                            : "Comma-separated names, products and jargon. Words only: sentences here can confuse recognition. Local models use them, and every transcript is checked for close misspellings.") {
                TextField("", text: $state.preferences.vocabulary, prompt: Text("Achraf, Kubernetes, Q3 roadmap"), axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 13)).lineLimit(1...4).focusEffectDisabled().padding(12)
            }
            SettingsSection(title: "Always write", footer: "Applied to every new transcript, whichever model made it. Correcting a word in a transcript offers to add it here.") {
                SpellingFixList(state: state)
            }
        }
        .animation(reduceMotion ? nil : Theme.selection, value: cloud)
    }
    var fallbackDetail: String {
        let model = state.preferences.model
        guard state.engine.ready(model) else { return "Download a local model below first. Until then, a failed upload leaves the recording saved for Transcribe Again." }
        return "Transcribes with \(model.fullName) on this Mac when the upload fails or Superwhisper isn’t connected."
    }
}

/// The user's spelling rules: heard on the left, written on the right.
struct SpellingFixList: View {
    @ObservedObject var state: AppState
    @State private var heard = ""
    @State private var write = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(spacing: 0) {
            ForEach(state.preferences.replacements) { fix in
                HStack(spacing: 10) {
                    Text(fix.heard).font(.system(size: 13)).foregroundStyle(Theme.secondary).strikethrough(color: Theme.secondary.opacity(0.5))
                    Image(systemName: "arrow.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.secondary)
                    Text(fix.write).font(.system(size: 13, weight: .medium))
                    Spacer()
                    Button { withAnimation(reduceMotion ? nil : Theme.feedback) { state.preferences.replacements.removeAll { $0.id == fix.id } } } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                        .buttonStyle(ControlStyle(kind: .quiet, compact: true, square: true)).help("Remove").accessibilityLabel("Remove \(fix.heard) to \(fix.write)")
                }
                .padding(.horizontal, 12).frame(minHeight: 36)
                .transition(.opacity)
                RowDivider()
            }
            HStack(spacing: 8) {
                TextField("", text: $heard, prompt: Text("Heard, e.g. Ashraf")).textFieldStyle(.plain).font(.system(size: 13)).focusEffectDisabled()
                Image(systemName: "arrow.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.secondary)
                TextField("", text: $write, prompt: Text("Write, e.g. Achraf")).textFieldStyle(.plain).font(.system(size: 13)).focusEffectDisabled().onSubmit(add)
                Button("Add", action: add).buttonStyle(ControlStyle(compact: true)).disabled(!canAdd)
            }
            .padding(.leading, 12).padding(.trailing, 8).frame(minHeight: 40)
        }
    }
    var canAdd: Bool {
        let a = heard.trimmingCharacters(in: .whitespaces), b = write.trimmingCharacters(in: .whitespaces)
        return !a.isEmpty && !b.isEmpty && a.lowercased() != b.lowercased()
    }
    func add() {
        guard canAdd else { return }
        let fix = SpellingFix(heard: heard.trimmingCharacters(in: .whitespaces), write: write.trimmingCharacters(in: .whitespaces))
        withAnimation(reduceMotion ? nil : Theme.feedback) {
            state.preferences.replacements.removeAll { $0.heard.lowercased() == fix.heard.lowercased() }
            state.preferences.replacements.append(fix)
        }
        heard = ""; write = ""
    }
}

/// The local speech models with what each is good at, its cost, and download or delete. Setup shows only `models`
/// and offers the download as its main button instead of per-row actions.
struct SpeechModelList: View {
    @ObservedObject var state: AppState
    var models = ASRModel.allCases.filter { !$0.isCloud }
    var offersActions = true
    var showsSections = true
    @State private var deleting: ASRModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var recommended: ASRModel { ASRModel.recommended(forMemory: ProcessInfo.processInfo.physicalMemory) }
    var body: some View {
        ForEach(Array(models.enumerated()), id: \.element) { index, model in
            if index > 0 { RowDivider() }
            if model == .whisperTurbo && offersActions && showsSections {
                MonoLabel("More models").frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 4)
            }
            row(model)
            if state.engine.downloading == model {
                VStack(alignment: .leading, spacing: 8) {
                    DotProgress(value: state.engine.fraction, dots: 40).frame(height: 6)
                    HStack {
                        Text(state.engine.message).font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
                        Spacer()
                        Button("Cancel") { state.cancelProcessing() }.buttonStyle(ControlStyle(kind: .quiet, compact: true))
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 12).padding(.leading, 28)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(reduceMotion ? nil : Theme.selection, value: state.engine.downloading)
        .confirmationDialog("Delete \(deleting?.name ?? "this model")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) { if let deleting { state.deleteModel(deleting) }; deleting = nil }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: { Text("This frees \(deleting?.size ?? "its space") on this Mac. Transcripts are kept, and you can download the model again.") }
    }
    func row(_ model: ASRModel) -> some View {
        let selected = state.preferences.model == model
        let installed = state.engine.ready(model)
        return HStack(alignment: .center, spacing: 12) {
            Button { withAnimation(reduceMotion ? nil : Theme.feedback) { state.preferences.model = model } } label: {
                HStack(alignment: .center, spacing: 12) {
                    ZStack {
                        Circle().strokeBorder(selected ? Theme.orange : Theme.secondary.opacity(0.4), lineWidth: 1.5).frame(width: 16, height: 16)
                        if selected { Circle().fill(Theme.orange).frame(width: 8, height: 8).transition(reduceMotion ? .identity : .scale) }
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(model.name).font(.system(size: 13, weight: selected ? .semibold : .regular))
                            if model == recommended { MonoLabel("Recommended", color: Theme.orangeText) }
                        }
                        Text("\(model.maker) · \(Self.languageLine(model))").font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
                        Text("\(model.size) download · \(String(format: "%.1f", model.memoryGB)) GB memory · 1 min in \(model.minuteSeconds) s")
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.secondary)
                    }
                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
            .accessibilityHint(installed ? "Installed" : "Not downloaded")
            if offersActions && installed {
                MonoLabel("Installed")
                Button { deleting = model } label: { Image(systemName: "trash").font(.system(size: 11, weight: .semibold)) }
                    .buttonStyle(ControlStyle(kind: .quiet, compact: true, square: true))
                    .help("Delete \(model.name)").accessibilityLabel("Delete \(model.name)")
            } else if offersActions {
                Button("Download") { state.runOperation { await state.install(model) } }
                    .buttonStyle(ControlStyle(kind: selected ? .primary : .secondary, compact: true))
                    .disabled(state.operationTask != nil)
            } else {
                MonoLabel(installed ? "Installed" : model.size)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .disabled(state.engine.busy)
    }
    static func languageLine(_ model: ASRModel) -> String {
        let count = model.languages.count == 2 ? model.languages.formatted(.list(type: .and)) : "\(model.languages.count) languages"
        switch model.languageMode {
        case .several: return "\(count), mixed freely"
        case .one: return "\(count), one at a time"
        case .automatic: return "\(count), detected automatically"
        }
    }
}

/// Language toggles for the selected model: the common ones it knows, any already chosen, the rest behind More.
/// One-language models treat the chips as a single choice; models that detect the language list what they know.
struct LanguageChips: View {
    @ObservedObject var state: AppState
    static let common = ["English", "Arabic", "French", "Spanish", "German", "Italian", "Portuguese", "Turkish", "Hindi", "Chinese", "Japanese", "Korean"]
    var model: ASRModel { state.preferences.transcriptionModel }
    var shown: [String] {
        let supported = model.languages
        return Self.common.filter(supported.contains) + state.preferences.languages.filter { supported.contains($0) && !Self.common.contains($0) }
    }
    var body: some View {
        if model.languageMode == .automatic {
            Text(model.languages.formatted(.list(type: .and)))
                .font(.system(size: 12.5)).foregroundStyle(Theme.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        } else {
            FlowLayout(spacing: 6) {
                ForEach(shown, id: \.self) { language in
                    ToggleChip(title: language, isOn: Binding(get: { isOn(language) }, set: { set(language, on: $0) }))
                }
                let rest = model.languages.filter { !shown.contains($0) }
                if !rest.isEmpty {
                    Menu {
                        ForEach(rest, id: \.self) { language in Button(language) { set(language, on: true) } }
                    } label: { HStack(spacing: 4) { Text("More"); Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)) } }
                    .menuStyle(.button).buttonStyle(ControlStyle(kind: .quiet, compact: true)).menuIndicator(.hidden).fixedSize()
                }
            }
        }
    }
    func isOn(_ language: String) -> Bool {
        model.languageMode == .one ? state.preferences.spokenLanguages(for: model).first == language : state.preferences.languages.contains(language)
    }
    /// Choices are kept across models: picking a language for a one-language model moves it to the front.
    func set(_ language: String, on: Bool) {
        if model.languageMode == .one {
            guard on else { return }
            state.preferences.languages.removeAll { $0 == language }
            state.preferences.languages.insert(language, at: 0)
        } else if on {
            if !state.preferences.languages.contains(language) { state.preferences.languages.append(language) }
        } else {
            state.preferences.languages.removeAll { $0 == language }
        }
    }
    static func summary(_ preferences: Preferences) -> String {
        let model = preferences.transcriptionModel
        let spoken = preferences.spokenLanguages(for: model)
        let unsupported = preferences.languages.filter { !model.languages.contains($0) }
        let missing = unsupported.formatted(.list(type: .and))
        let note = unsupported.isEmpty ? "" : " \(model.name) doesn’t support \(missing)."
        if model.isCloud {
            return spoken.contains("Arabic")
                ? "Scribe listens for Arabic and keeps English or French said in between."
                : "Scribe detects the language by itself" + (spoken.count == 1 ? ", expecting \(spoken[0])." : ", including people switching languages.")
        }
        switch model.languageMode {
        case .automatic:
            return "\(model.name) detects the language of each sentence by itself" + (unsupported.isEmpty ? "." : ", and doesn’t support \(missing).")
        case .one:
            return spoken.first.map { "Everything is transcribed as \($0). \(model.name) transcribes one language per meeting." }
                ?? "Choose the language people speak: \(model.name) transcribes one language per meeting."
        case .several:
            let base = switch spoken.count {
            case 0: "Any of \(model.languages.count) languages is detected."
            case 1: "Everything is transcribed as \(spoken[0])."
            default: "Each sentence is recognized as \(spoken.formatted(.list(type: .or)))."
            }
            return base + note + " Choose only the languages people speak, so short sounds can’t be mistaken for other languages. Dialects such as Saudi Arabic count as Arabic."
        }
    }
}

struct StorageSettings: View {
    @ObservedObject var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// A retention that would delete audio as soon as it is saved, waiting for confirmation.
    @State private var pending: (days: Int, meetings: Int)?
    var retention: Binding<Int> {
        Binding(get: { state.preferences.retentionDays }, set: { days in
            guard days != state.preferences.retentionDays else { return }
            let meetings = state.meetings.filter { !state.isProtected($0.id) && $0.audioExpired(after: days, now: Date()) }.count
            if meetings > 0 { pending = (days, meetings) } else { state.preferences.retentionDays = days }
        })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSection(title: "Audio", footer: "Only audio of transcribed meetings is deleted. Transcripts and notes are kept, and incomplete recordings are never removed.") {
                SettingsRow(title: "Delete audio after") {
                    Segmented(options: [(0, "Never"), (1, "1 d"), (7, "7 d"), (14, "14 d"), (30, "30 d"), (90, "90 d")], selection: retention)
                }
            }
            SettingsSection(title: "Library", footer: "Everything stays on this Mac. Use FileVault for encryption, and keep this folder out of cloud sync.") {
                SettingsRow(title: "Location", detail: state.library.root.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")) {
                    Button("Show in Finder") { NSWorkspace.shared.open(state.library.root) }.buttonStyle(ControlStyle(compact: true))
                }
            }
        }
        .confirmationDialog(pending.map { "Delete the audio of \($0.meetings == 1 ? "1 meeting" : "\($0.meetings) meetings") now?" } ?? "Delete audio now?",
                            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            Button("Delete Audio", role: .destructive) {
                if let days = pending?.days { withAnimation(reduceMotion ? nil : Theme.selection) { state.preferences.retentionDays = days } }
                pending = nil
            }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: {
            Text("\(pending?.meetings == 1 ? "Its transcript and notes are" : "Their transcripts and notes are") kept. The audio moves to the Trash.")
        }
    }
}

struct CreditsSettings: View {
    @ObservedObject var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let icon = LogoGlyph.appIcon(size: 192)
    static let website = URL(string: "https://ultra.achraf.tn")!
    static let author = URL(string: "https://achraf.tn")!
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development"
    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    @State private var hovering = false
    @State private var diagnosticsCopied = false
    var updater: Updater { state.updater }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 8) {
                Image(nsImage: Self.icon).resizable().frame(width: 96, height: 96)
                    .scaleEffect(reduceMotion || !hovering ? 1 : 1.04).animation(reduceMotion ? nil : .snappy(duration: 0.25), value: hovering)
                    .onHover { hovering = $0 }
                    .accessibilityHidden(true)
                Text("Ultra Transcribe").font(.system(size: 20, weight: .semibold)).tracking(-0.4)
                MonoLabel("Version \(version)\(build.map { " (\($0))" } ?? "")")
                Text("Private meeting transcripts from your menu bar.").font(.system(size: 12.5)).foregroundStyle(Theme.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 8).padding(.bottom, 24)
            SettingsSection(title: "Updates", footer: "Checks read the public release list on GitHub. Nothing about you or your meetings is sent. Installing moves this copy to the Trash and relaunches.") {
                updateRow
                if case .available(let release) = updater.state, let notes = release.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
                    RowDivider()
                    Text(notes).font(.system(size: 11.5)).foregroundStyle(Theme.secondary).lineLimit(10).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }
                RowDivider()
                SettingsToggle(title: "Check automatically", detail: "Once a day; tells you when a new version is out.", isOn: $state.preferences.checkForUpdates)
            }
            .animation(reduceMotion ? nil : Theme.feedback, value: updater.state)
            SettingsSection(title: "Support", footer: "Copies the app version, macOS, your mode and models, and the last lines of the speech engine log. No keys, names, titles or transcripts.") {
                SettingsRow(title: "Diagnostics", detail: diagnosticsCopied ? "Copied. Paste it into a bug report." : "For a bug report or a support email.") {
                    Button(diagnosticsCopied ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(state.diagnostics(), forType: .string)
                        diagnosticsCopied = true
                    }
                    .buttonStyle(ControlStyle(compact: true))
                }
            }
            SettingsSection(title: "Links") {
                SettingsRow(title: "Website", detail: "ultra.achraf.tn") {
                    Link(destination: Self.website) { LinkLabel("Open") }.buttonStyle(ControlStyle(compact: true))
                }
                RowDivider()
                SettingsRow(title: "Made by", detail: "achraf.tn") {
                    Link(destination: Self.author) { LinkLabel("Open") }.buttonStyle(ControlStyle(compact: true))
                }
                RowDivider()
                SettingsRow(title: "All releases", detail: "github.com/Ashref-dev/ultra-meet-v2") {
                    Link(destination: Updater.releasesPage) { LinkLabel("Open") }.buttonStyle(ControlStyle(compact: true))
                }
            }
            SettingsSection(title: "Built with", footer: "Speech recognition runs locally on MLX through mlx-audio, or with ElevenLabs Scribe in Superwhisper mode. Voices are told apart on this Mac with WeSpeaker (CC BY 4.0) and code adapted from Cicada (Apache-2.0). AI notes use OpenRouter or Superwhisper, only when you ask.") {
                HStack(spacing: 6) {
                    ForEach(["Qwen3-ASR", "MLX", "WeSpeaker", "Cicada", "SwiftUI"], id: \.self) { name in
                        Text(name).font(.system(size: 11.5, weight: .medium)).padding(.horizontal, 8).frame(height: 20)
                            .background(Theme.background, in: RoundedRectangle(cornerRadius: Theme.chipRadius, style: .continuous))
                    }
                    Spacer(minLength: 0)
                }
                .padding(12)
            }
        }
    }
    @ViewBuilder var updateRow: some View {
        switch updater.state {
        case .idle:
            SettingsRow(title: "Version \(version)", detail: "Look for a newer version on GitHub.") { checkButton("Check Now") }
        case .checking:
            SettingsRow(title: "Checking for updates…") { DotProgress(value: nil, dots: 10).frame(width: 50, height: 5) }
        case .current(let date):
            SettingsRow(title: "You’re up to date", detail: "Version \(version) · checked \(date.formatted(.relative(presentation: .named)))") { checkButton("Check Again") }
        case .available(let release):
            SettingsRow(title: "Version \(release.version?.description ?? release.tag) is available", detail: busy ? "Finish recording and transcribing first." : "You have \(version).") {
                HStack(spacing: 6) {
                    Link(destination: release.page) { LinkLabel("Notes") }.buttonStyle(ControlStyle(kind: .quiet, compact: true))
                    Button(release.archive == nil ? "Download…" : "Install and Relaunch") { Task { await updater.install(release) { busy } } }
                        .buttonStyle(ControlStyle(kind: .primary, compact: true)).disabled(busy)
                }
            }
        case .installing(let step):
            SettingsRow(title: step, detail: "Ultra Transcribe relaunches when it’s done.") { DotProgress(value: nil, dots: 10).frame(width: 50, height: 5) }
        case .failed(let message):
            SettingsRow(title: "Update didn’t work", detail: message) {
                HStack(spacing: 6) {
                    Link(destination: Updater.releasesPage) { LinkLabel("GitHub") }.buttonStyle(ControlStyle(kind: .quiet, compact: true))
                    checkButton("Try Again")
                }
            }
        }
    }
    /// Installing quits the app, so it waits for recordings and transcriptions to finish.
    var busy: Bool { state.activeID != nil || state.isWorking || state.starting || state.analyzingID != nil }
    func checkButton(_ title: String) -> some View {
        Button(title) { Task { await updater.check() } }.buttonStyle(ControlStyle(compact: true))
    }
}
