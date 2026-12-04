// File naming rules, YAML quoting and the folder-export layout are adapted from Cicada
// (github.com/wquguru/cicada, Sources/Cicada/FolderExport.swift and RichCopy.swift), Apache License 2.0.
import AppKit
import CryptoKit
import Foundation

enum ExportFormat: String, CaseIterable, Identifiable {
    case markdown, word, subtitles, text
    var id: String { rawValue }
    var title: String {
        switch self {
        case .markdown: return "Markdown"
        case .word: return "Word"
        case .subtitles: return "Subtitles (SRT)"
        case .text: return "Plain text"
        }
    }
    var fileExtension: String {
        switch self {
        case .markdown: return "md"
        case .word: return "docx"
        case .subtitles: return "srt"
        case .text: return "txt"
        }
    }
}

enum MeetingExport {
    /// With `frontmatter`, Obsidian YAML comes first. Values are quoted so a title like `Q3: "plan"` or a duration like
    /// `12:30` (YAML 1.1 reads it as a number) stays a string.
    static func markdown(_ m: Meeting, frontmatter: Bool) -> String {
        guard frontmatter else { return m.markdown }
        let total = max(0, Int(m.keptDuration))
        let speakers = m.keptSegments.map(\.speaker).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return """
        ---
        title: \(quote(m.title))
        date: \(m.createdAt.ISO8601Format())
        duration: \(quote(String(format: "%02d:%02d", total / 60, total % 60)))
        speech_model: \(quote(m.model.fullName))
        speakers: [\(speakers.map(quote).joined(separator: ", "))]
        tags: [meeting]
        ---
        """ + "\n\n" + m.markdown
    }

    static func text(_ m: Meeting) -> String { MarkdownHTML.plain(m.markdown) }

    /// One cue per kept line in time order. A blank line ends an SRT cue, so line breaks inside a line become spaces.
    static func srt(_ m: Meeting) -> String {
        let lines = m.keptSegments.enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
        return lines.enumerated().map { index, line in
            let text = line.text.components(separatedBy: .newlines).filter { !$0.isEmpty }.joined(separator: " ")
            return "\(index + 1)\n\(srtTime(line.start)) --> \(srtTime(max(line.start, line.end)))\n\(line.speaker): \(text)\n"
        }.joined(separator: "\n")
    }

    /// The HTML importer runs WebKit, which Apple requires on the main thread.
    @MainActor static func word(_ m: Meeting) throws -> Data {
        let failure = AppError.message("Couldn’t create the Word document. Export as Markdown or plain text instead.")
        do {
            let html = Data(MarkdownHTML.html(m.markdown).utf8)
            let text = try NSAttributedString(data: html, options: [.documentType: NSAttributedString.DocumentType.html, .characterEncoding: String.Encoding.utf8.rawValue], documentAttributes: nil)
            let data = try text.data(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
            // A .docx is a zip archive; anything else would open as a broken file in Word.
            guard data.starts(with: Data("PK".utf8)) else { throw failure }
            return data
        } catch {
            throw failure
        }
    }

    @MainActor static func data(_ m: Meeting, format: ExportFormat) throws -> Data {
        switch format {
        case .markdown: return Data(markdown(m, frontmatter: false).utf8)
        case .word: return try word(m)
        case .subtitles: return Data(srt(m).utf8)
        case .text: return Data(text(m).utf8)
        }
    }

    /// "YYYY-MM-DD Title.ext" without characters that Finder, Obsidian links or other systems reject, cut to 120 UTF-8
    /// bytes at a character boundary so Arabic or emoji titles never end in a broken character.
    static func fileName(_ m: Meeting, format: ExportFormat) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        let banned = Set("/\\:*?\"<>|#^[]".unicodeScalars)
        let cleaned = String(String.UnicodeScalarView(m.title.unicodeScalars.map { banned.contains($0) || $0.value < 0x20 ? " " : $0 }))
        let title = cleaned.split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        let suffix = "." + format.fileExtension
        var stem = formatter.string(from: m.createdAt)
        for character in title.isEmpty ? "" : " " + title {
            guard stem.utf8.count + String(character).utf8.count + suffix.utf8.count <= 120 else { break }
            stem.append(character)
        }
        return stem.trimmingCharacters(in: CharacterSet(charactersIn: " .")) + suffix
    }

    private static func srtTime(_ seconds: Double) -> String {
        let ms = max(0, Int((seconds * 1000).rounded()))
        return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60000 % 60, ms / 1000 % 60, ms % 1000)
    }

    private static func quote(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where scalar.value < 0x20: out += String(format: "\\u%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }
}

/// Renders the Markdown subset AI notes use (see `MarkdownNotes`): headings # to ###, bullets, "- [ ]" tasks, quotes,
/// **bold**, *italic*, `code` and links. Emphasis needs text right inside its stars, so "5 * 3 * 2" in a transcript
/// line stays as said.
enum MarkdownHTML {
    private enum Marker { case bullet, open, done }
    private enum Block { case heading(Int, String), item(Marker, String, nested: Bool), quote(String), paragraph(String), blank }
    private enum Inline { case text(String), strong(String), em(String), code(String), link(String, String) }

    static func html(_ markdown: String) -> String {
        var body = ""
        var depth = 0
        for line in markdown.components(separatedBy: .newlines) {
            let block = classify(line)
            let target: Int
            if case .item(_, _, let nested) = block { target = nested ? 2 : 1 } else { target = 0 }
            while depth > target { body += "</ul>\n"; depth -= 1 }
            while depth < target { body += "<ul>\n"; depth += 1 }
            switch block {
            case .heading(let level, let text): body += "<h\(level)>\(inlineHTML(text))</h\(level)>\n"
            case .item(.bullet, let text, _): body += "<li>\(inlineHTML(text))</li>\n"
            case .item(.open, let text, _): body += "<li class=\"task\">\u{2610} \(inlineHTML(text))</li>\n"
            case .item(.done, let text, _): body += "<li class=\"task\">\u{2611} \(inlineHTML(text))</li>\n"
            case .quote(let text): body += "<blockquote>\(inlineHTML(text))</blockquote>\n"
            case .paragraph(let text): body += "<p dir=\"auto\">\(inlineHTML(text))</p>\n"
            case .blank: break
            }
        }
        body += String(repeating: "</ul>\n", count: depth)
        let style = "body{font-family:-apple-system,\"Helvetica Neue\",Helvetica,Arial,sans-serif;font-size:14px;line-height:1.5;color:#1d1d1f}h1{font-size:24px}h2{font-size:18px}h3{font-size:15px}code{font-family:Menlo,monospace;font-size:13px}li.task{list-style:none}blockquote{color:#6e6e73;margin-left:12px}"
        return "<!DOCTYPE html>\n<html><head><meta charset=\"utf-8\"><style>\(style)</style></head><body>\n\(body)</body></html>\n"
    }

    /// The same subset as readable text without Markdown syntax: markers become bullets and ballot boxes.
    static func plain(_ markdown: String) -> String {
        markdown.components(separatedBy: .newlines).map { line in
            switch classify(line) {
            case .heading(_, let text), .quote(let text), .paragraph(let text): return inlinePlain(text)
            case .item(let marker, let text, let nested):
                let bullet = switch marker { case .bullet: "\u{2022}"; case .open: "\u{2610}"; case .done: "\u{2611}" }
                return (nested ? "  " : "") + bullet + " " + inlinePlain(text)
            case .blank: return ""
            }
        }.joined(separator: "\n")
    }

    private static func classify(_ raw: String) -> Block {
        let line = raw.trimmingCharacters(in: .whitespaces)
        let nested = raw.hasPrefix("  ") || raw.hasPrefix("\t")
        if line.isEmpty { return .blank }
        for (prefix, marker) in [("- [ ] ", Marker.open), ("* [ ] ", .open), ("- [x] ", .done), ("- [X] ", .done), ("* [x] ", .done), ("- ", .bullet), ("* ", .bullet)] where line.hasPrefix(prefix) {
            return .item(marker, String(line.dropFirst(prefix.count)), nested: nested)
        }
        let hashes = line.prefix { $0 == "#" }.count
        if hashes > 0, line.dropFirst(hashes).first == " " { return .heading(min(hashes, 3), String(line.dropFirst(hashes + 1))) }
        if line.hasPrefix(">") { return .quote(line.dropFirst().trimmingCharacters(in: .whitespaces)) }
        return .paragraph(line)
    }

    private static func inlines(_ line: String) -> [Inline] {
        let parts = line.components(separatedBy: "`")
        var out: [Inline] = []
        for (index, part) in parts.enumerated() {
            // Odd parts sit between backticks; an unmatched last backtick stays literal.
            if index % 2 == 1 {
                if parts.count % 2 == 1 || index < parts.count - 1 { out.append(.code(part)); continue }
                out.append(.text("`"))
            }
            var rest = part[...]
            let pattern = #/\[([^\]]+)\]\(([^)\s]+)\)|\*\*(\S(?:.*?\S)?)\*\*|\*(\S(?:.*?\S)?)\*/#
            while let match = rest.firstMatch(of: pattern) {
                if match.range.lowerBound > rest.startIndex { out.append(.text(String(rest[..<match.range.lowerBound]))) }
                if let label = match.output.1, let url = match.output.2 {
                    let safe = ["http:", "https:", "mailto:"].contains { url.lowercased().hasPrefix($0) }
                    out.append(safe ? .link(String(label), String(url)) : .text(String(label)))
                } else if let strong = match.output.3 {
                    out.append(.strong(String(strong)))
                } else if let em = match.output.4 {
                    out.append(.em(String(em)))
                }
                rest = rest[match.range.upperBound...]
            }
            if !rest.isEmpty { out.append(.text(String(rest))) }
        }
        return out
    }

    private static func inlineHTML(_ line: String) -> String {
        inlines(line).map { piece in
            switch piece {
            case .text(let text): return escape(text)
            case .strong(let text): return "<strong>\(escape(text))</strong>"
            case .em(let text): return "<em>\(escape(text))</em>"
            case .code(let text): return "<code>\(escape(text))</code>"
            case .link(let label, let url): return "<a href=\"\(escape(url))\">\(escape(label))</a>"
            }
        }.joined()
    }

    private static func inlinePlain(_ line: String) -> String {
        inlines(line).map { piece in
            switch piece {
            case .text(let text), .strong(let text), .em(let text), .code(let text): return text
            case .link(let label, let url): return label == url ? url : "\(label) (\(url))"
            }
        }.joined()
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}

enum RichCopy {
    /// Puts HTML, RTF and the Markdown source on the pasteboard in one write, so Mail and Pages paste formatting and
    /// editors paste Markdown.
    @MainActor static func copy(markdown: String) {
        let html = MarkdownHTML.html(markdown)
        let item = NSPasteboardItem()
        item.setString(markdown, forType: .string)
        item.setString(html, forType: .html)
        // Without RTF, apps still get HTML and the Markdown text, so a failed conversion only drops one flavor.
        if let text = try? NSAttributedString(data: Data(html.utf8), options: [.documentType: NSAttributedString.DocumentType.html, .characterEncoding: String.Encoding.utf8.rawValue], documentAttributes: nil),
           let rtf = text.rtf(from: NSRange(location: 0, length: text.length), documentAttributes: [:]) {
            item.setData(rtf, forType: .rtf)
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([item])
    }
}

enum FolderExport {
    /// Writes the meeting with frontmatter into `folder` (an Obsidian vault, for example) and returns the file and the
    /// SHA-256 of what was written. Pass the hash from the last write: if the file changed since, the user edited it,
    /// so it is left alone and the result is nil. A first write never replaces another file of the same name; it picks
    /// "Title 2.md", "Title 3.md" instead.
    /// `previousFile` is the name the last write used: while the title is the same, that file keeps being updated,
    /// even when it was numbered ("Title 2.md") because another file had the name first.
    static func write(_ m: Meeting, to folder: URL, previousHash: String?, previousFile: String? = nil) throws -> (url: URL, hash: String)? {
        let data = Data(MeetingExport.markdown(m, frontmatter: true).utf8)
        let hash = sha256(data)
        let name = MeetingExport.fileName(m, format: .markdown)
        let stem = (name as NSString).deletingPathExtension
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var url = folder.appendingPathComponent(name)
            if let previousHash, let previousFile, previousFile == name || previousFile.wholeMatch(of: #/(.+) \d+\.md/#).map({ String($0.output.1) == stem }) == true {
                url = folder.appendingPathComponent(previousFile)
                if let current = try existingHash(url), current != previousHash { return nil }
            } else if let previousHash, previousFile == nil {
                if let current = try existingHash(url), current != previousHash { return nil }
            } else {
                var number = 2
                while let current = try existingHash(url), current != hash {
                    url = folder.appendingPathComponent("\(stem) \(number).md")
                    number += 1
                }
            }
            if try existingHash(url) != hash { try data.write(to: url, options: .atomic) }
            return (url, hash)
        } catch {
            throw AppError.message("Couldn’t save “\(name)” in \(folder.lastPathComponent). Check that the folder is available and you can write to it.")
        }
    }

    private static func existingHash(_ url: URL) throws -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return sha256(try Data(contentsOf: url))
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
