import Foundation

/// Runs the Codex CLI or Claude Code the user is signed in to, so Ask can use their ChatGPT or Claude plan. Each run is
/// one question in a fresh empty folder, with every tool turned off and nothing saved, so the CLI can only answer.
enum AskCLI {
    static let timeout: TimeInterval = 180

    /// Apps opened from the Finder don't get the shell's PATH: known install folders first, then the login shell.
    static func locate(_ provider: AskProvider) async -> URL? {
        guard let name = command(provider) else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let folders = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.npm-global/bin", "\(home)/.bun/bin", "\(home)/.claude/local"]
        if let known = folders.map({ URL(fileURLWithPath: $0).appendingPathComponent(name) }).first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) {
            return known
        }
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        // Shell startup files may print; the path is the last line that is one.
        let output = await capture(URL(fileURLWithPath: shell), ["-lic", "command -v \(name)"]) ?? ""
        guard let path = output.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }).last(where: { $0.hasPrefix("/") }),
              FileManager.default.isExecutableFile(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }
    /// The version number alone: "2.1.336 (Claude Code)" and "codex-cli 0.172.0" both give the digits.
    static func version(_ url: URL) async -> String? {
        let words = await capture(url, ["--version"])?.split(whereSeparator: \.isWhitespace) ?? []
        return words.first { $0.first?.isNumber == true }.map(String.init)
    }
    static func arguments(_ provider: AskProvider, model: String, system: String) -> [String] {
        let chosen = model.trimmingCharacters(in: .whitespaces)
        switch provider {
        case .codex:
            // --ignore-user-config keeps the user's MCP servers and instructions out; sign-in still comes from ~/.codex.
            let tools = ["shell_tool", "apps", "plugins", "memories", "browser_use", "computer_use", "in_app_browser"].flatMap { ["--disable", $0] }
            return ["exec", "--json", "--skip-git-repo-check", "--ephemeral", "--ignore-user-config", "--ignore-rules", "--sandbox", "read-only", "--color", "never"]
                + tools + ["-c", "web_search=\"disabled\""] + (chosen.isEmpty ? [] : ["-m", chosen]) + ["-"]
        case .claudeCode:
            // --safe-mode skips the user's hooks, plugins, MCP servers and CLAUDE.md; --system-prompt replaces the coding one.
            return ["-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages", "--tools", "", "--no-session-persistence",
                    "--safe-mode", "--strict-mcp-config", "--disable-slash-commands", "--system-prompt", system] + (chosen.isEmpty ? [] : ["--model", chosen])
        case .openRouter, .openAI, .anthropic:
            return []
        }
    }
    /// What goes to stdin: the conversation as plain text. Codex has no system prompt flag, so it gets the rules first.
    static func prompt(_ provider: AskProvider, system: String, messages: [AskMessage]) -> String {
        var conversation = messages.last?.text ?? ""
        if messages.count > 1 {
            let earlier = messages.dropLast().map { "\($0.role == .user ? "User" : "Assistant"): \($0.text)" }.joined(separator: "\n\n")
            conversation = "Conversation so far:\n\n\(earlier)\n\nAnswer the user's latest message:\n\n\(conversation)"
        }
        return provider == .codex ? "\(system)\n\n---\n\n\(conversation)" : conversation
    }

    static func run(_ provider: AskProvider, model: String, system: String, messages: [AskMessage], onText: (String) -> Void) async throws {
        guard let url = await locate(provider) else {
            throw AppError.message("\(provider.title) isn’t installed on this Mac. Install it and sign in, or choose another provider in Settings → Ask.")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("UltraTranscribe-Ask-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let errorURL = folder.appendingPathComponent("stderr.txt")
        FileManager.default.createFile(atPath: errorURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let errorLog = try FileHandle(forWritingTo: errorURL)
        defer { try? errorLog.close() }
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = url
        process.arguments = arguments(provider, model: model, system: system)
        process.currentDirectoryURL = folder
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = ([url.deletingLastPathComponent().path, "/usr/bin", "/bin", "/usr/sbin", "/sbin", "/opt/homebrew/bin"]).joined(separator: ":")
        environment["NO_COLOR"] = "1"
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errorLog
        try process.run()
        let started = Date()
        defer { if process.isRunning { process.terminate() } }
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        defer { deadline.cancel() }
        // A CLI that exits before reading its prompt must not kill the app with SIGPIPE; its exit status says why.
        let writer = input.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        let prompt = Data(prompt(provider, system: system, messages: messages).utf8)
        DispatchQueue.global().async {
            try? writer.write(contentsOf: prompt)
            try? writer.close()
        }
        var parser = AskCLIParser(provider: provider)
        try await withTaskCancellationHandler {
            var line: [UInt8] = []
            for try await byte in output.fileHandleForReading.bytes {
                guard byte == 10 else { line.append(byte); continue }
                if let text = try parser.feed(String(decoding: line, as: UTF8.self)) { onText(text) }
                line.removeAll(keepingCapacity: true)
            }
            if !line.isEmpty, let text = try parser.feed(String(decoding: line, as: UTF8.self)) { onText(text) }
        } onCancel: {
            process.terminate()
        }
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { process.waitUntilExit(); continuation.resume() }
        }
        try Task.checkCancellation()
        if process.terminationReason == .uncaughtSignal && Date().timeIntervalSince(started) >= timeout - 1 {
            throw AppError.message("\(provider.title) took more than 3 minutes to answer. Try a narrower question or fewer meetings.")
        }
        guard process.terminationStatus == 0 else {
            let log = (try? String(contentsOf: errorURL, encoding: .utf8)) ?? ""
            let reason = log.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty }
            throw AppError.message("\(provider.title) stopped with an error: \(reason.map { String($0.prefix(200)) } ?? "exit code \(process.terminationStatus)").")
        }
        if let text = parser.finish() { onText(text) }
    }

    private static func command(_ provider: AskProvider) -> String? {
        switch provider {
        case .codex: return "codex"
        case .claudeCode: return "claude"
        case .openRouter, .openAI, .anthropic: return nil
        }
    }
    /// Standard output of a short command, or nil when it fails or takes more than 10 seconds.
    private static func capture(_ url: URL, _ arguments: [String]) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                let process = Process()
                let pipe = Pipe()
                process.executableURL = url
                process.arguments = arguments
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                guard (try? process.run()) != nil else { return continuation.resume(returning: nil) }
                DispatchQueue.global().asyncAfter(deadline: .now() + 10) { if process.isRunning { process.terminate() } }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil)
            }
        }
    }
}

/// Reads CLI output line by line. Claude Code streams Anthropic events inside `stream_event`; Codex sends whole
/// messages and may narrate before answering, so only its last message of the turn is the answer.
struct AskCLIParser {
    let provider: AskProvider
    private var lastMessage: String?
    private var answered = false

    init(provider: AskProvider) { self.provider = provider }

    mutating func feed(_ line: String) throws -> String? {
        let text = try read(line)
        if text != nil { answered = true }
        return text
    }
    /// Codex's answer when its output ended without a turn.completed event.
    mutating func finish() -> String? {
        defer { lastMessage = nil }
        return lastMessage
    }
    private mutating func read(_ line: String) throws -> String? {
        guard let event = SSE.object(line) else {
            return provider == .codex && !line.isEmpty ? line + "\n" : nil
        }
        switch (provider, event["type"] as? String) {
        case (.claudeCode, "stream_event"):
            guard let inner = event["event"] as? [String: Any], inner["type"] as? String == "content_block_delta" else { return nil }
            return SSE.text(in: inner).flatMap { $0.isEmpty ? nil : $0 }
        case (.claudeCode, "result"):
            let result = event["result"] as? String
            if event["is_error"] as? Bool == true { throw AppError.message("Claude Code: \(result.map { String($0.prefix(300)) } ?? "the request failed").") }
            return answered ? nil : result
        case (.codex, "item.completed"):
            guard let item = event["item"] as? [String: Any], item["type"] as? String == "agent_message" else { return nil }
            lastMessage = item["text"] as? String
            return nil
        case (.codex, "turn.completed"):
            return finish()
        case (.codex, "turn.failed"):
            let message = ((event["error"] as? [String: Any])?["message"] as? String) ?? "the request failed"
            throw AppError.message("Codex CLI: \(message.prefix(300))")
        default:
            return nil
        }
    }
}
