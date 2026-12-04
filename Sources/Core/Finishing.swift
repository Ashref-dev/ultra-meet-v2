import Foundation

extension AppState {
    /// Spellings every transcript should use: Names and terms, then the names and nicknames of People, word by word.
    var knownSpellings: [String] {
        let names: [String] = people.flatMap { person in [person.name] + person.aliases }
        return preferences.terms + names.flatMap { name in name.split(separator: " ").map(String.init) }
    }
    /// What every new transcript goes through, whichever model made it: spelling fixes, then voices on this Mac.
    func finish(_ segments: [TranscriptSegment], meetingID: UUID, configuration: Preferences) async -> [TranscriptSegment] {
        var lines = Corrections.apply(segments, fixes: preferences.replacements, terms: knownSpellings)
        if preferences.identifyVoices { lines = await identifyVoices(in: lines, meetingID: meetingID) }
        return applyHuddleNames(lines, meetingID: meetingID)
    }
}

