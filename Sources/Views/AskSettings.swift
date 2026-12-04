import SwiftUI

extension AskProvider {
    /// The saved key for this provider, read only when the user opens Ask or its settings.
    func storedKey() -> String? {
        switch self {
        case .openRouter: let key = Keychain.read(); return key.isEmpty ? nil : key
        default: return keychainAccount.flatMap { Keychain.stored($0) }
        }
    }
}

/// Who answers questions about meetings: the user's own key or signed-in CLI.
struct AskSettings: View {
    @ObservedObject var state: AppState
    enum Status: Equatable { case idle, checking, valid(String), invalid(String) }
    @State private var status = Status.idle
    @State private var key = ""
    @State private var saved: [AskProvider: Bool] = [:]
    @State private var located: [AskProvider: String] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var provider: AskProvider { state.preferences.askProvider }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSection(title: "Answer with", footer: "Ask sends the question and the relevant parts of your meetings as text. It never uses your Superwhisper plan.") {
                ForEach(Array(AskProvider.allCases.enumerated()), id: \.element) { index, option in
                    if index > 0 { RowDivider() }
                    row(option)
                }
            }
            if provider.needsKey && provider != .openRouter {
                SettingsSection(title: "\(provider.title) key", footer: "Stored in your macOS Keychain and sent only to \(provider == .openAI ? "api.openai.com" : "api.anthropic.com").") {
                    HStack(spacing: 8) {
                        Image(systemName: "key").font(.system(size: 11)).foregroundStyle(Theme.secondary)
                        SecureField("", text: $key, prompt: Text(provider == .openAI ? "sk-…" : "sk-ant-…"))
                            .textFieldStyle(.plain).font(.system(size: 13, design: .monospaced)).focusEffectDisabled().onSubmit(saveKey)
                        Button(saved[provider] == true ? "Replace" : "Save", action: saveKey).buttonStyle(ControlStyle(kind: .primary, compact: true))
                            .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if saved[provider] == true {
                            Button("Remove", role: .destructive) { removeKey() }.buttonStyle(ControlStyle(kind: .quiet, compact: true))
                        }
                    }
                    .padding(.horizontal, 12).frame(minHeight: 44)
                }
                .transition(.opacity)
            }
            SettingsSection(title: "Model", footer: provider.isCLI ? "Leave empty to use the CLI’s own default. It runs in an empty folder with its tools turned off." : nil) {
                HStack(spacing: 8) {
                    TextField("", text: $state.preferences.askModel, prompt: Text(provider.defaultModel.isEmpty ? "Default" : provider.defaultModel))
                        .textFieldStyle(.plain).font(.system(size: 13, design: .monospaced)).focusEffectDisabled()
                    Button(status == .checking ? "Checking" : "Test", action: test).buttonStyle(ControlStyle(compact: true)).disabled(status == .checking || !ready)
                }
                .padding(.leading, 12).padding(.trailing, 8).frame(minHeight: 44)
                if status != .idle {
                    RowDivider()
                    statusLine.padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                }
            }
        }
        .animation(reduceMotion ? nil : Theme.selection, value: provider)
        .onChange(of: provider) { _, _ in status = .idle; key = "" }
        .task { await refresh() }
    }
    var ready: Bool { provider.isCLI ? located[provider] != nil : saved[provider] == true }
    var model: String { state.preferences.askModel.trimmingCharacters(in: .whitespaces).isEmpty ? provider.defaultModel : state.preferences.askModel.trimmingCharacters(in: .whitespaces) }
    func row(_ option: AskProvider) -> some View {
        let selected = option == provider
        return Button { withAnimation(reduceMotion ? nil : Theme.feedback) { state.preferences.askProvider = option } } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle().strokeBorder(selected ? Theme.orange : Theme.secondary.opacity(0.4), lineWidth: 1.5).frame(width: 16, height: 16)
                    if selected { Circle().fill(Theme.orange).frame(width: 8, height: 8).transition(reduceMotion ? .identity : .scale) }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.title).font(.system(size: 13, weight: selected ? .semibold : .regular))
                    Text(option.detail).font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
                }
                Spacer()
                availability(option)
            }
            .padding(.horizontal, 12).padding(.vertical, 8).frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
    @ViewBuilder func availability(_ option: AskProvider) -> some View {
        if option.isCLI {
            if let version = located[option] { MonoLabel(version.isEmpty ? "Found" : "Found · \(version)", color: Theme.youText) } else { MonoLabel("Not installed") }
        } else if saved[option] == true {
            MonoLabel("Key saved", color: Theme.youText)
        } else if option == .openRouter {
            Button("Add Key") { state.settingsPane = .analysis }.buttonStyle(TextLinkStyle()).font(.system(size: 11.5))
        } else {
            MonoLabel("No key")
        }
    }
    @ViewBuilder var statusLine: some View {
        switch status {
        case .idle: EmptyView()
        case .checking: HStack(spacing: 6) { DotProgress(value: nil, dots: 10).frame(width: 50, height: 5); Text("Asking \(provider.title)…").font(.system(size: 11.5)).foregroundStyle(Theme.secondary) }
        case .valid(let detail): Label(detail, systemImage: "checkmark.circle.fill").font(.system(size: 11.5)).foregroundStyle(Theme.youText).lineLimit(1)
        case .invalid(let message): Label(message, systemImage: "xmark.circle.fill").font(.system(size: 11.5)).foregroundStyle(Theme.destructive).lineLimit(3)
        }
    }
    func refresh() async {
        for option in AskProvider.allCases where option.needsKey { saved[option] = state.readAskKey(option) != nil }
        for option in AskProvider.allCases where option.isCLI {
            if let url = await AskCLI.locate(option) { located[option] = await AskCLI.version(url) ?? "" } else { located[option] = nil }
        }
    }
    func saveKey() {
        guard let account = provider.keychainAccount else { return }
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        do {
            try Keychain.save(value, account: account)
            key = ""
            saved[provider] = true
            test()
        } catch { status = .invalid(error.localizedDescription) }
    }
    func removeKey() {
        guard let account = provider.keychainAccount else { return }
        do { try Keychain.save("", account: account); saved[provider] = false; status = .idle }
        catch { status = .invalid(error.localizedDescription) }
    }
    func test() {
        status = .checking
        let provider = provider, model = model
        Task {
            do { status = .valid(try await AskClient.check(provider: provider, model: model, key: state.readAskKey(provider))) }
            catch { status = .invalid(error.localizedDescription) }
        }
    }
}
