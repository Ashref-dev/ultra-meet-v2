import Foundation

/// Server-sent events from language model APIs, in the Anthropic, Gemini and OpenAI shapes.
enum SSE {
    /// The payload of one `data:` line; nil for comments, other fields and OpenAI's `[DONE]` marker.
    static func payload(_ line: String) -> String? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        return payload == "[DONE]" ? nil : payload
    }
    static func object(_ payload: String) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any]
    }
    /// Text in one event, or in a plain JSON answer when a gateway doesn't stream.
    static func text(in event: [String: Any]) -> String? {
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
    /// The message of an error sent inside a stream: `{"type":"error","error":{...}}` (Anthropic) or `{"error":{...}}`
    /// (OpenAI, OpenRouter).
    static func error(in event: [String: Any]) -> String? {
        if let error = event["error"] as? [String: Any] { return (error["message"] as? String) ?? "unknown error" }
        return event["error"] as? String
    }
}
