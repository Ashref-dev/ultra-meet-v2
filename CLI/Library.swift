import Foundation

/// A read-only view of one meeting.json. The app target can't be imported, so this decodes only what the CLI needs and
/// tolerates missing or unknown keys, so old and future meetings both load.
struct Line: Decodable {
    var start: Double
    var end: Double
    var text: String
    var source: String
    var language: String?
    var voice: Int?
    var name: String?

    private enum Keys: String, CodingKey { case start, end, text, source, language, voice, name }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        start = (try? c.decodeIfPresent(Double.self, forKey: .start)) ?? 0
        end = (try? c.decodeIfPresent(Double.self, forKey: .end)) ?? start
        text = (try? c.decodeIfPresent(String.self, forKey: .text)) ?? ""
        source = (try? c.decodeIfPresent(String.self, forKey: .source)) ?? ""
        language = try? c.decodeIfPresent(String.self, forKey: .language)
        voice = try? c.decodeIfPresent(Int.self, forKey: .voice)
        name = try? c.decodeIfPresent(String.self, forKey: .name)
    }

    /// Same rule as the app's `TranscriptSegment.speaker`, plus a stored name when one exists.
    var speaker: String {
        switch source {
        case "microphone": return "You"
        case "system": return name ?? voice.map { "Colleague \($0)" } ?? "Colleagues"
        default: return name ?? voice.map { "Speaker \($0)" } ?? "Speaker"
        }
    }
}

struct Record: Decodable {
    var id: String
    var title: String
    var createdAt: Date
    var duration: Double
    var status: String
    var segments: [Line]
    var notes: String
    var summary: String
    var analysisModel: String?
    var keepFrom: Double?
    var keepUntil: Double?

    private enum Keys: String, CodingKey { case id, title, createdAt, duration, status, segments, notes, summary, analysisModel, keepFrom, keepUntil }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(String.self, forKey: .id)
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? "Untitled meeting"
        createdAt = (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? Date(timeIntervalSinceReferenceDate: 0)
        duration = (try? c.decodeIfPresent(Double.self, forKey: .duration)) ?? 0
        status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? "ready"
        segments = (try? c.decodeIfPresent([Line].self, forKey: .segments)) ?? []
        notes = (try? c.decodeIfPresent(String.self, forKey: .notes)) ?? ""
        summary = (try? c.decodeIfPresent(String.self, forKey: .summary)) ?? ""
        analysisModel = try? c.decodeIfPresent(String.self, forKey: .analysisModel)
        keepFrom = try? c.decodeIfPresent(Double.self, forKey: .keepFrom)
        keepUntil = try? c.decodeIfPresent(Double.self, forKey: .keepUntil)
    }

    var shortID: String { String(id.prefix(8)).lowercased() }
    var isTrimmed: Bool { keepFrom != nil || keepUntil != nil }
    var length: Double { max(duration, segments.map(\.end).max() ?? 0) }
    var keptRange: ClosedRange<Double> {
        let end = length
        let start = min(max(0, keepFrom ?? 0), end)
        return start...max(start, min(keepUntil ?? end, end))
    }
    /// Mirrors `Meeting.keptSegments`: a line starting exactly at the kept end is left out.
    var kept: [Line] {
        guard isTrimmed else { return segments }
        let range = keptRange
        return segments.filter { $0.start >= range.lowerBound && (keepUntil == nil || $0.start < range.upperBound) }
    }
    var keptDuration: Double { isTrimmed ? keptRange.upperBound - keptRange.lowerBound : duration }
}

enum LookupError: Error {
    case notFound(String), ambiguous(String, Int), empty

    var message: String {
        switch self {
        case .notFound(let key): return "No meeting matches \"\(key)\"."
        case .ambiguous(let key, let count): return "\"\(key)\" matches \(count) meetings; type more of the id."
        case .empty: return "The library has no meetings yet."
        }
    }
}

struct Library {
    let root: URL

    static var defaultRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("UltraTranscribe", isDirectory: true)
    }

    /// Newest first. Unreadable meetings are skipped: one broken file must not hide the rest.
    func meetings() -> [Record] {
        let folder = root.appendingPathComponent("Meetings")
        let directories = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return directories.compactMap { directory in
            guard let data = try? Data(contentsOf: directory.appendingPathComponent("meeting.json")) else { return nil }
            return try? JSONDecoder().decode(Record.self, from: data)
        }.sorted { $0.createdAt > $1.createdAt }
    }

    func find(_ key: String) throws -> Record {
        let all = meetings()
        if key == "latest" {
            guard let first = all.first else { throw LookupError.empty }
            return first
        }
        let matches = all.filter { $0.id.lowercased().hasPrefix(key.lowercased()) }
        switch matches.count {
        case 0: throw LookupError.notFound(key)
        case 1: return matches[0]
        default: throw LookupError.ambiguous(key, matches.count)
        }
    }
}

extension String {
    /// Same folding as the app's search: case, accents, Arabic diacritics, hamza seats, tatweel, taa marbuta, alif maqsura.
    var searchFolded: String {
        var folded = folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        for (variant, plain) in [("أ", "ا"), ("إ", "ا"), ("آ", "ا"), ("ٱ", "ا"), ("ة", "ه"), ("ى", "ي"), ("ـ", "")] {
            folded = folded.replacingOccurrences(of: variant, with: plain)
        }
        return folded
    }
}
