import Foundation

/// Who answers Ask questions: an API key the user owns, or a command-line tool they are signed in to. Never the
/// Superwhisper plan. Raw values are stored in preferences; never rename one.
enum AskProvider: String, Codable, CaseIterable, Identifiable {
    case openRouter, openAI, anthropic, codex, claudeCode
    var id: String { rawValue }
    var title: String {
        switch self {
        case .openRouter: return "OpenRouter"
        case .openAI: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .codex: return "Codex CLI"
        case .claudeCode: return "Claude Code"
        }
    }
    var detail: String {
        switch self {
        case .openRouter: return "Your OpenRouter API key, the same one AI notes use"
        case .openAI: return "Your OpenAI API key"
        case .anthropic: return "Your Anthropic API key"
        case .codex: return "Your ChatGPT plan, through the Codex CLI"
        case .claudeCode: return "Your Claude plan, through Claude Code"
        }
    }
    var needsKey: Bool { keychainAccount != nil }
    /// "openrouter" is the account AI notes already use; read it with `Keychain.read()`, which migrates old keys.
    var keychainAccount: String? {
        switch self {
        case .openRouter: return "openrouter"
        case .openAI: return "openai"
        case .anthropic: return "anthropic"
        case .codex, .claudeCode: return nil
        }
    }
    /// An empty model leaves the choice to the CLI.
    var defaultModel: String {
        switch self {
        case .openRouter: return "anthropic/claude-sonnet-4.5"
        case .openAI: return "gpt-5.2"
        case .anthropic: return "claude-sonnet-4-5"
        case .codex: return ""
        case .claudeCode: return "sonnet"
        }
    }
    var isCLI: Bool { keychainAccount == nil }
}

struct AskMessage: Codable, Equatable {
    enum Role: String, Codable { case user, assistant }
    let role: Role
    let text: String
}

enum AskClient {
    private static let session = URLSession(configuration: .ephemeral)

    /// Text deltas of the answer to the last message. Cancelling the consuming task stops the request or the CLI.
    static func stream(provider: AskProvider, model: String, system: String, messages: [AskMessage], key: String?) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    if provider.isCLI {
                        try await AskCLI.run(provider, model: model, system: system, messages: messages) { continuation.yield($0) }
                    } else {
                        try await streamHTTP(try request(provider: provider, model: model, system: system, messages: messages, key: key), provider: provider) { continuation.yield($0) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    /// Sends a one-word prompt; returns what answered, for Settings.
    static func check(provider: AskProvider, model: String, key: String?) async throws -> String {
        var answer = ""
        for try await delta in stream(provider: provider, model: model, system: "Reply with the single word OK.", messages: [AskMessage(role: .user, text: "Ping")], key: key) {
            answer += delta
        }
        guard !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AppError.message("\(provider.title) returned an empty answer. Try another model in Settings → Ask.")
        }
        let name = model.isEmpty ? "the default model" : model
        if provider.isCLI, let url = await AskCLI.locate(provider), let version = await AskCLI.version(url) {
            return "\(provider.title) \(version) answered with \(name)"
        }
        return "\(provider.title) answered with \(name)"
    }

    static func request(provider: AskProvider, model: String, system: String, messages: [AskMessage], key: String?) throws -> URLRequest {
        struct Message: Encodable { let role: String; let content: String }
        struct Chat: Encodable { let model: String; let stream = true; let messages: [Message] }
        struct Messages: Encodable { let model: String; let max_tokens = 4096; let stream = true; let system: String; let messages: [Message] }
        guard let key = key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            throw AppError.message("Add your \(provider.title) API key in Settings → Ask.")
        }
        let turns = messages.map { Message(role: $0.role.rawValue, content: $0.text) }
        let url: URL
        var request: URLRequest
        switch provider {
        case .openRouter, .openAI:
            url = provider == .openRouter ? URL(string: "https://openrouter.ai/api/v1/chat/completions")! : URL(string: "https://api.openai.com/v1/chat/completions")!
            request = URLRequest(url: url)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            if provider == .openRouter { request.setValue("Ultra Transcribe", forHTTPHeaderField: "X-Title") }
            request.httpBody = try JSONEncoder().encode(Chat(model: model, messages: [Message(role: "system", content: system)] + turns))
        case .anthropic:
            request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            request.httpBody = try JSONEncoder().encode(Messages(model: model, system: system, messages: turns))
        case .codex, .claudeCode:
            throw AppError.message("\(provider.title) runs on this Mac and takes no API key.")
        }
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        return request
    }
    /// The text of one line of a streamed answer; throws when the provider reports an error mid-stream.
    static func delta(_ line: String, provider: AskProvider) throws -> String? {
        guard let payload = SSE.payload(line), let event = SSE.object(payload) else { return nil }
        if let message = SSE.error(in: event) { throw AppError.message("\(provider.title) stopped answering: \(message.prefix(200))") }
        return SSE.text(in: event).flatMap { $0.isEmpty ? nil : $0 }
    }
    static func failure(_ provider: AskProvider, status: Int, detail: String?) -> AppError {
        switch status {
        case 401, 403: return .message("\(provider.title) didn’t accept this API key. Check it in Settings → Ask.")
        case 402: return .message("Your \(provider.title) account is out of credits. Add credits, then try again.")
        case 429: return .message("\(provider.title) is rate-limiting requests or your quota is used up. Wait a moment or check your plan, then try again.")
        case 500...: return .message("\(provider.title) is unavailable right now (\(status)). Try again in a moment.")
        default: return .message("\(provider.title): \(detail ?? "request failed") (\(status)). Check the model in Settings → Ask.")
        }
    }

    private static func streamHTTP(_ request: URLRequest, provider: AskProvider, onText: (String) -> Void) async throws {
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do { (bytes, response) = try await session.bytes(for: request) }
        catch { throw mapped(error, provider: provider) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            var body = Data()
            for try await byte in bytes { body.append(byte); if body.count > 4096 { break } }
            throw failure(provider, status: status, detail: SSE.object(String(decoding: body, as: UTF8.self)).flatMap(SSE.error))
        }
        do {
            for try await line in bytes.lines {
                if let text = try delta(line, provider: provider) { onText(text) }
            }
        } catch let error as AppError { throw error }
        catch { throw mapped(error, provider: provider) }
    }
    private static func mapped(_ error: Error, provider: AskProvider) -> Error {
        guard let error = error as? URLError else { return error }
        switch error.code {
        case .cancelled: return CancellationError()
        case .timedOut: return AppError.message("\(provider.title) took too long to answer. Try again, or pick a faster model in Settings → Ask.")
        default: return AppError.message("Couldn’t reach \(provider.title). Check your internet connection.")
        }
    }
}
