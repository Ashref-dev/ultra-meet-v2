import SwiftUI

/// Renders the small Markdown subset the analysis prompt asks for: headings, bullets, task checkboxes and inline emphasis.
/// Transcript times the notes cite, such as [03:12], become links that play the meeting from there.
/// Equatable on the text only, so parent updates (timers, progress) skip re-parsing unchanged notes.
struct MarkdownNotes: View, Equatable {
    let text: String
    var seek: ((Double) -> Void)?
    static func == (a: MarkdownNotes, b: MarkdownNotes) -> Bool { a.text == b.text && (a.seek == nil) == (b.seek == nil) }
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, raw in
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("### ") {
                    MonoLabel(String(line.dropFirst(4)), color: .primary).padding(.top, 8)
                } else if line.hasPrefix("#") {
                    Text(line.drop(while: { $0 == "#" || $0 == " " }))
                        .font(.system(size: line.hasPrefix("# ") ? 20 : 16, weight: .semibold)).tracking(-0.2)
                        .padding(.top, 16).padding(.bottom, 2)
                } else if let task = taskText(line) {
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Image(systemName: task.done ? "checkmark.square.fill" : "square").font(.system(size: 12)).foregroundStyle(Theme.orange)
                        inline(task.text)
                    }
                } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Circle().fill(Theme.orange).frame(width: 4, height: 4).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 4 }
                        inline(String(line.dropFirst(2)))
                    }
                    .padding(.leading, raw.hasPrefix("  ") ? 16 : 0)
                } else if line == "None." || line == "None" {
                    Text("None").font(.system(size: 14)).foregroundStyle(Theme.secondary)
                } else if !line.isEmpty {
                    inline(line)
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SeekLinks(seek: seek))
    }
    /// Handles the notes' own time links only when the meeting can play, leaving other links to the caller.
    private struct SeekLinks: ViewModifier {
        let seek: ((Double) -> Void)?
        @ViewBuilder func body(content: Content) -> some View {
            if let seek {
                content.environment(\.openURL, OpenURLAction { url in
                    guard url.scheme == MarkdownNotes.scheme, let seconds = Double(url.host() ?? "") else { return .systemAction }
                    seek(seconds)
                    return .handled
                })
            } else {
                content
            }
        }
    }
    func taskText(_ line: String) -> (done: Bool, text: String)? {
        for (prefix, done) in [("- [ ] ", false), ("- [x] ", true), ("- [X] ", true), ("* [ ] ", false)] where line.hasPrefix(prefix) {
            return (done, String(line.dropFirst(prefix.count)))
        }
        return nil
    }
    func inline(_ line: String) -> some View {
        var text = (try? AttributedString(markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(line)
        for run in text.runs where run.link != nil {
            text[run.range].foregroundColor = Theme.orangeText
            if run.link?.scheme == "ultra-ask" { text[run.range].font = .system(size: 12, weight: .medium, design: .monospaced) }
        }
        Self.linkCitations(in: &text, playable: seek != nil)
        return Text(text).font(.system(size: 14)).lineSpacing(5).fixedSize(horizontal: false, vertical: true)
    }
    static let scheme = "ultra-seek"
    /// "[03:12]" and "[03:12, 17:40]": each time becomes a small monospaced link (plain secondary text when the meeting
    /// can't play).
    static func linkCitations(in text: inout AttributedString, playable: Bool) {
        let plain = String(text.characters)
        for match in plain.matches(of: #/\[(\d{1,2}:\d{2}(?::\d{2})?(?:\s*[,;–-]\s*\d{1,2}:\d{2}(?::\d{2})?)*)\]/#).reversed() {
            for time in plain[match.range].matches(of: #/\d{1,2}:\d{2}(?::\d{2})?/#) {
                guard let seconds = seconds(String(time.output)),
                      let lower = AttributedString.Index(time.range.lowerBound, within: text),
                      let upper = AttributedString.Index(time.range.upperBound, within: text) else { continue }
                if playable { text[lower..<upper].link = URL(string: "\(scheme)://\(Int(seconds))") }
                text[lower..<upper].font = .system(size: 11.5, weight: .medium, design: .monospaced)
                text[lower..<upper].foregroundColor = playable ? Theme.orangeText : Theme.secondary
            }
            guard let lower = AttributedString.Index(match.range.lowerBound, within: text), let upper = AttributedString.Index(match.range.upperBound, within: text) else { continue }
            for bracket in [lower, text.index(beforeCharacter: upper)] { text[bracket..<text.index(afterCharacter: bracket)].foregroundColor = Theme.secondary.opacity(0.6) }
        }
    }
    static func seconds(_ time: String) -> Double? {
        let parts = time.split(separator: ":").compactMap { Double($0) }
        guard parts.count >= 2 else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }
}
