import Foundation

/// The request triple of a Superwhisper license. All three go with every request; `x-id` must be the captured one,
/// because the signature is bound to it. Kept in the Keychain as one item, never in preferences or logs.
struct SuperwhisperCredentials: Codable, Equatable, Sendable {
    var license: String
    var signature: String
    var requestID: String
    enum CodingKeys: String, CodingKey { case license = "license_key", signature, requestID = "request_id" }
    private static let account = "superwhisper"
    /// Where the swpipe command-line client keeps the same triple.
    static let swpipeFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/swpipe/direct.json")

    var trimmed: SuperwhisperCredentials {
        SuperwhisperCredentials(license: license.trimmingCharacters(in: .whitespacesAndNewlines), signature: signature.trimmingCharacters(in: .whitespacesAndNewlines), requestID: requestID.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    var isComplete: Bool { ![license, signature, requestID].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
    static func stored() -> SuperwhisperCredentials? {
        Keychain.stored(account).flatMap { try? JSONDecoder().decode(Self.self, from: Data($0.utf8)) }.flatMap { $0.isComplete ? $0 : nil }
    }
    func save() throws {
        try Keychain.save(String(decoding: try JSONEncoder().encode(trimmed), as: UTF8.self), account: Self.account)
    }
    static func remove() throws { try Keychain.save("", account: account) }
    static func importSwpipe() throws -> SuperwhisperCredentials {
        guard let data = try? Data(contentsOf: swpipeFile) else { throw AppError.message("No swpipe credentials were found at ~/.config/swpipe/direct.json.") }
        guard let credentials = try? JSONDecoder().decode(Self.self, from: data), credentials.isComplete else {
            throw AppError.message("~/.config/swpipe/direct.json doesn’t contain a license key, signature and request ID.")
        }
        return credentials.trimmed
    }
}

/// Superwhisper's cloud: ElevenLabs Scribe v2 for speech and the language models of the user's Superwhisper plan.
enum Superwhisper {
    struct LanguageModel: Decodable, Hashable { let id: String; let name: String }
    private static let base = URL(string: "https://api.superwhisper.com/")!
    private static let session = URLSession(configuration: .ephemeral)

    static func catalog(_ credentials: SuperwhisperCredentials) async throws -> [LanguageModel] {
        struct Envelope: Decodable { let models: [LanguageModel] }
        var request = request("models/language/cloud", credentials: credentials)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return try JSONDecoder().decode(Envelope.self, from: await send(request)).models
    }
    /// Uploads one track. `file` is the field name the endpoint expects; `audio` is rejected as a missing file.
    static func transcribe(audio: URL, languageCode: String?, credentials: SuperwhisperCredentials) async throws -> ScribeTranscript {
        let boundary = "UltraTranscribe-\(UUID().uuidString)"
        var body = Data()
        var fields = [("no_verbatim", "false"), ("diarize", "true")]
        if let languageCode { fields.append(("language_code", languageCode)) }
        for (name, value) in fields {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.m4a\"\r\nContent-Type: audio/mp4\r\n\r\n".utf8))
        body.append(try Data(contentsOf: audio))
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var request = request("elevenlabs/v1/transcribe", credentials: credentials)
        request.httpMethod = "POST"
        request.timeoutInterval = 900
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return try JSONDecoder().decode(ScribeTranscript.self, from: await send(request))
    }
    static func analyze(meeting: Meeting, template: AnalysisTemplate, model: String, credentials: SuperwhisperCredentials) async throws -> MeetingAnalysis {
        guard !meeting.keptSegments.isEmpty else { throw AppError.message("There’s no transcript to analyze yet.") }
        let text = try await complete(model: model, system: OpenRouter.instructions(template), user: meeting.analysisInput, credentials: credentials)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AppError.message("The model returned an empty answer. Try again or choose another model in Settings → AI Analysis.")
        }
        return MeetingAnalysis.parse(text)
    }
    /// The proxy routes by model family: Claude and Gemini take Anthropic-style bodies on their own paths, everything
    /// else (GPT, Grok) the OpenAI chat format. Answers always stream.
    static func complete(model: String, system: String, user: String, credentials: SuperwhisperCredentials) async throws -> String {
        struct Message: Encodable { let role: String; let content: String }
        struct Messages: Encodable { let model: String; let max_tokens = 8192; let stream = true; let system: String; let messages: [Message] }
        struct Chat: Encodable { let model: String; let max_tokens = 8192; let stream = true; let messages: [Message] }
        let path = model.hasPrefix("claude") ? "anthropic/v1/messages" : model.hasPrefix("gemini") ? "gemini/v1/messages" : "v1/chat/completions"
        var request = request(path, credentials: credentials)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = path == "v1/chat/completions"
            ? try JSONEncoder().encode(Chat(model: model, messages: [Message(role: "system", content: system), Message(role: "user", content: user)]))
            : try JSONEncoder().encode(Messages(model: model, system: system, messages: [Message(role: "user", content: user)]))
        return streamedText(String(decoding: try await send(request), as: UTF8.self))
    }
    /// Text of a streamed answer in any of the three shapes the proxy returns (Anthropic, Gemini, OpenAI), or of a
    /// plain JSON answer when a gateway doesn't stream.
    static func streamedText(_ body: String) -> String {
        let events = body.components(separatedBy: .newlines).compactMap { line -> String? in
            guard line.hasPrefix("data:") else { return nil }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            return payload == "[DONE]" ? nil : payload
        }
        let payloads = events.isEmpty ? [body] : events
        return payloads.compactMap { payload -> String? in
            guard let object = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { return nil }
            return text(in: object)
        }.joined()
    }
    private static func text(in event: [String: Any]) -> String? {
        if let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta" { return delta["text"] as? String }
        if let block = event["content_block"] as? [String: Any] { return block["text"] as? String }
        if let candidates = event["candidates"] as? [[String: Any]] {
            return candidates.flatMap { (($0["content"] as? [String: Any])?["parts"] as? [[String: Any]]) ?? [] }.compactMap { $0["text"] as? String }.joined()
        }
        if let choices = event["choices"] as? [[String: Any]] {
            return choices.compactMap { (($0["delta"] ?? $0["message"]) as? [String: Any])?["content"] as? String }.joined()
        }
        if let content = event["content"] as? [[String: Any]] { return content.compactMap { $0["text"] as? String }.joined() }
        return nil
    }
    private static func request(_ path: String, credentials: SuperwhisperCredentials) -> URLRequest {
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.timeoutInterval = 30
        request.setValue(credentials.license, forHTTPHeaderField: "x-license")
        request.setValue(credentials.signature, forHTTPHeaderField: "x-signature")
        request.setValue(credentials.requestID, forHTTPHeaderField: "x-id")
        request.setValue("macos", forHTTPHeaderField: "x-platform")
        return request
    }
    private static func send(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch let error as URLError where error.code == .timedOut { throw AppError.message("Superwhisper took too long to answer. Try again.") }
        catch is URLError { throw AppError.message("Couldn’t reach Superwhisper. Check your internet connection.") }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard !(200..<300).contains(status) else { return data }
        switch status {
        case 401: throw AppError.message("Superwhisper didn’t accept your credentials. Import them again in Settings → Cloud.")
        case 403: throw AppError.message("Superwhisper refused the request (403). Check your credentials in Settings → Cloud, or try again later.")
        case 413: throw AppError.message("This recording is too large for Superwhisper to transcribe in one piece.")
        case 429: throw AppError.message("Superwhisper is rate-limiting requests. Wait a moment and try again.")
        case 500...: throw AppError.message("Superwhisper is unavailable right now (\(status)). Try again in a moment.")
        default: throw AppError.message("Superwhisper: \(detail(data) ?? "request failed") (\(status)).")
        }
    }
    /// A short reason from an error body, which is JSON or plain text depending on the route.
    private static func detail(_ data: Data) -> String? {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let nested = (object["error"] as? [String: Any])?["message"] ?? (object["detail"] as? [String: Any])?["message"]
            if let message = (nested ?? object["error"] ?? object["message"] ?? object["detail"]) as? String { return String(message.prefix(200)) }
        }
        let text = String(decoding: data.prefix(200), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

/// What Scribe returns for one track: words and spacing with times in seconds and, with diarization, a speaker label.
struct ScribeTranscript: Decodable, Sendable {
    struct Word: Decodable, Sendable {
        let text: String
        let start: Double
        let end: Double
        let type: String?
        let speakerID: String?
        let logprob: Double?
        enum CodingKeys: String, CodingKey { case text, start, end, type, logprob, speakerID = "speaker_id" }
    }
    let languageCode: String?
    let words: [Word]
    enum CodingKeys: String, CodingKey { case words, languageCode = "language_code" }
    init(languageCode: String?, words: [Word]) { self.languageCode = languageCode; self.words = words }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        languageCode = try values.decodeIfPresent(String.self, forKey: .languageCode)
        words = try values.decodeIfPresent([Word].self, forKey: .words) ?? []
    }
}

/// Turns Scribe's words into transcript lines.
enum Scribe {
    /// Scribe detects the language itself. Choosing Arabic sends its code, which also keeps English and French said in
    /// between (verified); a single other language is sent as a hint; otherwise nothing.
    static func languageHint(_ chosen: [String]) -> String? {
        if chosen.contains("Arabic") { return "ara" }
        guard chosen.count == 1 else { return nil }
        return ["English": "eng", "French": "fra", "Spanish": "spa", "German": "deu", "Italian": "ita", "Portuguese": "por", "Dutch": "nld", "Turkish": "tur", "Russian": "rus", "Hindi": "hin", "Chinese": "zho", "Japanese": "jpn", "Korean": "kor"][chosen[0]]
    }
    /// One line per stretch of one voice: a new line when the voice changes, after a pause, or at the end of a
    /// sentence once a line runs long. Voices are numbered in order of appearance, only when a track has several.
    static func lines(_ transcript: ScribeTranscript, source: String, chosen: [String]) -> [TranscriptSegment] {
        struct Line { var speaker: String?; var start: Double; var end: Double; var text = ""; var logprobs: [Double] = [] }
        var lines: [Line] = []
        for word in transcript.words.sorted(by: { $0.start < $1.start }) {
            if word.type == "spacing" {
                if !lines.isEmpty { lines[lines.count - 1].text += word.text }
                continue
            }
            guard word.type == nil || word.type == "word", !word.text.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            if var line = lines.last {
                let speaker = word.speakerID ?? line.speaker
                let ended = line.text.trimmingCharacters(in: .whitespaces).last.map { ".?!؟。".contains($0) } ?? false
                let length = word.start - line.start
                if speaker == line.speaker && word.start - line.end <= 1.5 && !(ended && length > 15) && length <= 40 {
                    line.text += word.text
                    line.end = max(line.end, word.end)
                    if let logprob = word.logprob { line.logprobs.append(logprob) }
                    lines[lines.count - 1] = line
                    continue
                }
                lines.append(Line(speaker: speaker, start: word.start, end: word.end, text: word.text, logprobs: word.logprob.map { [$0] } ?? []))
            } else {
                lines.append(Line(speaker: word.speakerID, start: word.start, end: word.end, text: word.text, logprobs: word.logprob.map { [$0] } ?? []))
            }
        }
        let speakers = lines.compactMap(\.speaker).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return lines.compactMap { line in
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            var segment = TranscriptSegment(start: line.start, end: max(line.end, line.start), text: text, source: source,
                                            language: language(of: text, detected: transcript.languageCode, chosen: chosen),
                                            confidence: line.logprobs.isEmpty ? nil : (exp(line.logprobs.reduce(0, +) / Double(line.logprobs.count)) * 1000).rounded() / 1000)
            if speakers.count > 1, let speaker = line.speaker, let index = speakers.firstIndex(of: speaker) { segment.voice = index + 1 }
            return segment
        }
    }
    /// Scribe names one language per file. Lines mostly in Arabic script are Arabic (or the Persian or Urdu it heard);
    /// other lines take the detected language, or, when that was Arabic, the first other language the user speaks.
    static func language(of text: String, detected code: String?, chosen: [String]) -> String? {
        let arabicScript = ["Arabic", "Persian", "Urdu"]
        let detected = code.flatMap { Locale(identifier: "en_US").localizedString(forLanguageCode: $0) }.map { $0.components(separatedBy: " (").first ?? $0 }
        let letters = text.unicodeScalars.filter(\.properties.isAlphabetic)
        guard !letters.isEmpty else { return detected }
        let arabic = letters.filter { (0x0600...0x06FF).contains($0.value) || (0x0750...0x077F).contains($0.value) || (0x08A0...0x08FF).contains($0.value) || (0xFB50...0xFEFF).contains($0.value) }.count
        if arabic * 2 > letters.count { return detected.flatMap { arabicScript.contains($0) ? $0 : nil } ?? "Arabic" }
        if let detected, !arabicScript.contains(detected) { return detected }
        return chosen.first { !arabicScript.contains($0) }
    }
    /// Drops microphone lines that only repeat what the Mac played through its speakers, as the local worker does.
    static func withoutEcho(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
        let others = segments.filter { $0.source != "microphone" }
        return segments.filter { segment in
            guard segment.source == "microphone" else { return true }
            let spoken = words(segment.text)
            guard !spoken.isEmpty else { return true }
            var heard = others.filter { $0.start < segment.end + 2 && $0.end > segment.start - 2 }.flatMap { words($0.text) }
            guard !heard.isEmpty else { return true }
            var matched = 0
            for word in spoken {
                if let index = heard.firstIndex(of: word) { heard.remove(at: index); matched += 1 }
            }
            return Double(matched) / Double(spoken.count) < 0.7
        }
    }
    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }
}
