import Foundation

enum Format {
    static func timestamp(_ seconds: Double) -> String {
        let value = max(0, Int(seconds))
        return value >= 3600 ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60) : String(format: "%02d:%02d", value / 60, value % 60)
    }

    static func line(_ line: Line) -> String { "[\(timestamp(line.start))] \(line.speaker): \(line.text)" }

    static func transcript(_ meeting: Record) -> String { meeting.kept.map(line).joined(separator: "\n") }

    /// Matches the app's `Meeting.markdown` export.
    static func markdown(_ meeting: Record) -> String {
        var sections = ["# \(meeting.title)", "\(meeting.createdAt.formatted(date: .complete, time: .shortened)) · \(timestamp(meeting.keptDuration))"]
        if !meeting.summary.isEmpty { sections += ["## Meeting notes", meeting.summary] }
        if !meeting.notes.isEmpty { sections += ["## My notes", meeting.notes] }
        sections += ["## Transcript", transcript(meeting)]
        return sections.joined(separator: "\n\n") + "\n"
    }

    static func listRow(_ meeting: Record) -> String {
        let date = meeting.createdAt.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        return "\(meeting.shortID)  \(date)  \(timestamp(meeting.keptDuration).padding(toLength: 8, withPad: " ", startingAt: 0))  \(meeting.title)"
    }

    private static let iso = ISO8601DateFormatter()

    static func summaryJSON(_ meeting: Record) -> [String: Any] {
        ["id": meeting.id, "title": meeting.title, "createdAt": iso.string(from: meeting.createdAt), "duration": meeting.keptDuration, "status": meeting.status]
    }

    static func fullJSON(_ meeting: Record) -> [String: Any] {
        var object = summaryJSON(meeting)
        object["notes"] = meeting.notes
        object["aiNotes"] = meeting.summary
        if let model = meeting.analysisModel { object["analysisModel"] = model }
        object["transcript"] = meeting.kept.map { line -> [String: Any] in
            var entry: [String: Any] = ["start": line.start, "end": line.end, "speaker": line.speaker, "source": line.source, "text": line.text]
            if let language = line.language { entry["language"] = language }
            return entry
        }
        return object
    }

    static func json(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }
}
