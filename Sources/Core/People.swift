import Foundation

/// Someone the user meets. `isMe` marks the person recording; everyone else can be recognized by voice on the Mac
/// audio track once their voice is learned from a meeting. Kept in `people.json` in the library, never sent anywhere
/// except as names, roles and nicknames in AI notes.
struct Person: Codable, Identifiable, Equatable, Hashable {
    var id = UUID()
    var name: String
    var role = ""
    /// What people call them on calls: first names, nicknames, spellings a transcript may use.
    var aliases: [String] = []
    var isMe = false
    /// Unit-length voiceprint (see `Voiceprints`), learned from meetings the user confirmed.
    var voiceprint: [Float]?
    var voiceMeetings = 0
    var updatedAt = Date()

    init(name: String, role: String = "", aliases: [String] = [], isMe: Bool = false) {
        self.name = name; self.role = role; self.aliases = aliases; self.isMe = isMe
    }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.value(.id, or: UUID())
        name = values.value(.name, or: "")
        role = values.value(.role, or: "")
        aliases = values.value(.aliases, or: [])
        isMe = values.value(.isMe, or: false)
        voiceprint = try? values.decodeIfPresent([Float].self, forKey: .voiceprint)
        voiceMeetings = values.value(.voiceMeetings, or: 0)
        updatedAt = values.value(.updatedAt, or: Date())
    }
    var initials: String {
        let words = name.split(separator: " ").prefix(2)
        return words.compactMap { $0.first.map(String.init) }.joined().uppercased()
    }
    var hasVoice: Bool { voiceprint != nil }
    /// "Mohamed (CTO), also called Moe" for AI notes.
    var describedForNotes: String {
        var text = name
        if !role.isEmpty { text += " (\(role))" }
        if !aliases.isEmpty { text += ", also called \(aliases.joined(separator: ", "))" }
        return text
    }
}

/// A likely match between a voice in a meeting and a person, shown for the user to confirm.
struct VoiceHint: Codable, Equatable, Hashable {
    var voice: Int
    var person: UUID
    var similarity: Double
}
