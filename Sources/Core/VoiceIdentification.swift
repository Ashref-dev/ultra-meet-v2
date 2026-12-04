import Foundation

/// Voiceprints for lines of one track, computed off the main actor.
enum VoicePass {
    struct Result: Sendable {
        let embeddings: [[Float]?]
        let voices: [Int?]
        let matches: [Int: VoiceMatch]
    }
    static func group(_ embeddings: [[Float]?], spans: [(start: Double, end: Double)], maxVoices: Int?, pool: [(id: UUID, embedding: [Float])]) -> Result {
        let samples = zip(embeddings, spans).map { VoiceSample(embedding: $0, duration: $1.end - $1.start) }
        let voices = VoiceGrouping.group(samples, maxVoices: maxVoices)
        let count = (voices.compactMap { $0 }.max() ?? -1) + 1
        let centroids = (0..<count).map { voice in SpeakerEmbedding.mean(zip(voices, embeddings).compactMap { $0.0 == voice ? $0.1 : nil }) ?? [] }
        return Result(embeddings: embeddings, voices: voices, matches: VoiceMatching.assign(centroids: centroids, candidates: pool))
    }
    static func embeddings(for spans: [(start: Double, end: Double)], track: URL, cache: URL) throws -> [[Float]?] {
        let model = try Voiceprints.load(cacheDirectory: cache)
        return try spans.map { span in
            try Task.checkCancellation()
            let length = min(span.end, span.start + Voiceprints.maxSeconds) - span.start
            guard length >= Voiceprints.minSeconds else { return nil }
            return model.embed(try VoiceAudio.samples(url: track, from: span.start, to: span.start + length))
        }
    }
}

extension AppState {
    var voiceCache: URL { library.root.appendingPathComponent("Voices", isDirectory: true) }

    /// Tells the colleagues on the Mac audio track apart and names the ones in People. The microphone is always You.
    /// One colleague on the call, as the user said, names every Mac audio line; otherwise voices are grouped (no more
    /// than the people the user said are on the call) and a voice is named only on a confident match. Confirmed
    /// names teach the person's voiceprint for next time.
    func identifyVoices(in lines: [TranscriptSegment], meetingID: UUID) async -> [TranscriptSegment] {
        guard let meeting = meetings.first(where: { $0.id == meetingID }) else { return lines }
        var lines = lines.map { line -> TranscriptSegment in
            var line = line
            if line.source != "microphone" { line.voice = nil; line.person = nil; line.name = nil }
            return line
        }
        let system = lines.indices.filter { lines[$0].source == "system" }
        guard !system.isEmpty, let track = MeetingLibrary.tracks(in: library.folder(meetingID)).first(where: { $0.source == "system" })?.url else { return lines }
        let participants = (meeting.participants ?? []).compactMap { person($0) }.filter { !$0.isMe }
        let guests = meeting.guests ?? 0
        engine.message = "Telling voices apart…"
        let spans = system.map { (start: lines[$0].start, end: lines[$0].end) }
        let cache = voiceCache
        let expected = participants.isEmpty && guests == 0 ? nil : participants.count + guests
        let pool = (participants.isEmpty ? colleagues : participants).compactMap { person in person.voiceprint.map { (id: person.id, embedding: $0) } }
        let single = participants.count == 1 && guests == 0
        // Embedding, grouping and matching all run off the main actor; only the results come back.
        let work = Task.detached(priority: .userInitiated) { () throws -> VoicePass.Result in
            let embeddings = try VoicePass.embeddings(for: spans, track: track, cache: cache)
            return single ? VoicePass.Result(embeddings: embeddings, voices: [], matches: [:]) : VoicePass.group(embeddings, spans: spans, maxVoices: expected, pool: pool)
        }
        guard let result = try? await withTaskCancellationHandler(operation: { try await work.value }, onCancel: { work.cancel() }) else { return lines }
        let embeddings = result.embeddings
        var hints: [VoiceHint] = []
        if participants.count == 1 && guests == 0 {
            let only = participants[0]
            for index in system { lines[index].person = only.id; lines[index].name = only.name }
            learnVoice(only.id, from: zip(embeddings, spans).map { ($0, $1.end - $1.start) })
        } else {
            let voices = result.voices
            let count = (voices.compactMap { $0 }.max() ?? -1) + 1
            var named: [Int: Person] = [:]
            for (voice, match) in result.matches {
                guard let person = person(match.id) else { continue }
                if match.kind == .confident { named[voice] = person } else { hints.append(VoiceHint(voice: voice + 1, person: person.id, similarity: Double(match.similarity))) }
            }
            // Everyone else on the call is accounted for: the one voice left must be the one person left.
            let unnamedVoices = (0..<count).filter { named[$0] == nil }
            let unnamedPeople = participants.filter { person in !named.values.contains { $0.id == person.id } }
            if guests == 0, unnamedVoices.count == 1, unnamedPeople.count == 1 { named[unnamedVoices[0]] = unnamedPeople[0]; hints.removeAll { $0.voice == unnamedVoices[0] + 1 } }
            for (offset, index) in system.enumerated() {
                guard let voice = voices[offset] else { continue }
                if count > 1 { lines[index].voice = voice + 1 }
                if let person = named[voice] { lines[index].person = person.id; lines[index].name = person.name }
            }
        }
        update(meetingID) { $0.voiceHints = hints.isEmpty ? nil : hints }
        return lines
    }
    /// Labels lines as a person (nil: unknown) and, when there is enough of their speech, learns their voice.
    func label(_ lineIDs: Set<UUID>, in meetingID: UUID, as personID: UUID?) {
        guard let meeting = meetings.first(where: { $0.id == meetingID }) else { return }
        let person = person(personID)
        let voices = Set(meeting.segments.filter { lineIDs.contains($0.id) }.compactMap(\.voice))
        update(meetingID) { meeting in
            meeting.segments = meeting.segments.map { line in
                guard lineIDs.contains(line.id) else { return line }
                var line = line
                line.person = person?.id
                line.name = person?.name
                return line
            }
            meeting.voiceHints = meeting.voiceHints?.filter { !voices.contains($0.voice) }
            meeting.notesStale = meeting.summary.isEmpty ? meeting.notesStale : true
        }
        guard let person, !person.isMe, !meeting.audioDeleted,
              let track = MeetingLibrary.tracks(in: library.folder(meetingID)).first(where: { $0.source == "system" })?.url else { return }
        let spans = meeting.segments.filter { lineIDs.contains($0.id) && $0.source == "system" }.map { (start: $0.start, end: $0.end) }
        let cache = voiceCache
        Task {
            guard let embeddings = try? await Task.detached(priority: .utility, operation: { try VoicePass.embeddings(for: spans, track: track, cache: cache) }).value else { return }
            learnVoice(person.id, from: zip(embeddings, spans).map { ($0, $1.end - $1.start) })
        }
    }
    /// Blends a meeting's speech into a person's voiceprint; too little speech teaches nothing.
    func learnVoice(_ personID: UUID, from clips: [([Float]?, Double)]) {
        let usable = clips.compactMap { clip in clip.0.map { (embedding: $0, duration: clip.1) } }
        guard let fresh = VoiceEnrollment.centroid(of: usable), var person = person(personID) else { return }
        person.voiceprint = person.voiceprint.flatMap { SpeakerEmbedding.blended(old: $0, fresh: fresh, sampleCount: person.voiceMeetings) } ?? fresh
        person.voiceMeetings += 1
        savePerson(person)
    }
    /// Runs voice identification again on a finished meeting, for example after changing who was on the call.
    func identifyVoicesAgain(_ meetingID: UUID) {
        guard identifyingID == nil, !isProtected(meetingID), let meeting = meetings.first(where: { $0.id == meetingID }), !meeting.audioDeleted, !meeting.segments.isEmpty else { return }
        identifyingID = meetingID
        Task {
            defer { identifyingID = nil }
            let identified = await identifyVoices(in: meeting.segments, meetingID: meetingID)
            let voices = Dictionary(uniqueKeysWithValues: identified.map { ($0.id, ($0.voice, $0.person, $0.name)) })
            // Only who spoke changes; text edited while voices were being told apart is kept.
            update(meetingID) { meeting in
                meeting.segments = meeting.segments.map { line in
                    guard let voice = voices[line.id] else { return line }
                    var line = line
                    (line.voice, line.person, line.name) = voice
                    return line
                }
                meeting.notesStale = meeting.summary.isEmpty ? meeting.notesStale : true
            }
        }
    }
}
