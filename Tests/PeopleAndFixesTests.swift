import AVFoundation
import XCTest
@testable import UltraTranscribe

final class PeopleAndFixesTests: XCTestCase {
    func testSettingsFrom073BecomeSuperwhisperModeAndKeepTheLocalModel() throws {
        let cloud = try JSONDecoder().decode(Preferences.self, from: Data(#"{"model":"scribe","analysisProvider":"superwhisper","superwhisperModel":"claude-sonnet-5-5"}"#.utf8))
        XCTAssertEqual(cloud.mode, .superwhisper)
        XCTAssertEqual(cloud.model, .best, "Scribe is never the local model")
        XCTAssertEqual(cloud.transcriptionModel, .scribe)
        XCTAssertEqual(cloud.analysisProvider, .superwhisper)
        XCTAssertEqual(cloud.analysisModel, "claude-sonnet-5-5")
        let notesOnly = try JSONDecoder().decode(Preferences.self, from: Data(#"{"model":"large","analysisProvider":"superwhisper"}"#.utf8))
        XCTAssertEqual(notesOnly.mode, .local, "a notes-only user never starts uploading audio after updating")
        XCTAssertEqual(notesOnly.model, .large)
        let scribeOnly = try JSONDecoder().decode(Preferences.self, from: Data(#"{"model":"scribe"}"#.utf8))
        XCTAssertEqual(scribeOnly.mode, .superwhisper)
        let local = try JSONDecoder().decode(Preferences.self, from: Data(#"{"model":"large"}"#.utf8))
        XCTAssertEqual(local.mode, .local)
        XCTAssertEqual(local.transcriptionModel, .large)
        XCTAssertEqual(local.analysisProvider, .openRouter)
        XCTAssertTrue(local.identifyVoices)
        XCTAssertTrue(local.hideFromScreenSharing)
        XCTAssertFalse(local.analyzeAfterTranscription)
        XCTAssertFalse(local.slackNames)
        var changed = Preferences()
        changed.mode = .superwhisper
        changed.replacements = [SpellingFix(heard: "Ashraf", write: "Achraf")]
        changed.folders = ["Lameh"]
        changed.askProvider = .claudeCode
        XCTAssertEqual(try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(changed)), changed)
    }

    func testSpellingFixesReplaceWholeWordsOnly() {
        let fixes = [SpellingFix(heard: "Ashraf", write: "Achraf"), SpellingFix(heard: "Ashraf Sekri", write: "Achraf Sekri")]
        XCTAssertEqual(Corrections.apply("ashraf, can you ask Ashrafs team?", fixes: fixes, terms: [], isWord: { _ in true }), "Achraf, can you ask Ashrafs team?")
        XCTAssertEqual(Corrections.apply("مرحبا Ashraf", fixes: fixes, terms: [], isWord: { _ in true }), "مرحبا Achraf")
    }

    func testCloseMatchesFixOnlyNonWordsNearAKnownTerm() {
        let terms = ["Greptile", "Langsmith", "Agents"]
        XCTAssertEqual(Corrections.apply("We compared Gratile and Graptile.", fixes: [], terms: terms, isWord: { _ in false }), "We compared Greptile and Greptile.")
        XCTAssertEqual(Corrections.apply("We compared Gratile.", fixes: [], terms: terms, isWord: { _ in true }), "We compared Gratile.", "a real word is never changed")
        XCTAssertEqual(Corrections.apply("The agent replied", fixes: [], terms: terms, isWord: { _ in false }), "The agent replied", "an inflection is not a misspelling")
        XCTAssertEqual(Corrections.apply("Longsmith", fixes: [], terms: terms, isWord: { _ in false }), "Langsmith")
        XCTAssertEqual(Corrections.apply("Kangsmith", fixes: [], terms: terms, isWord: { _ in false }), "Kangsmith", "a different first letter is not a misspelling")
        XCTAssertEqual(Corrections.editDistance("greptile", "gratile"), 2)
        XCTAssertEqual(Corrections.editDistance("ab", "ba"), 1)
        XCTAssertFalse(Corrections.isEnglishWord("Graptile"))
        XCTAssertTrue(Corrections.isEnglishWord("meeting"))
    }

    func testACorrectionThatSwapsOneWordTeachesAFix() {
        let fix = Corrections.swappedWord(from: "Ashraf will deploy on Friday.", to: "Achraf will deploy on Friday.")
        XCTAssertEqual(fix?.heard, "Ashraf")
        XCTAssertEqual(fix?.write, "Achraf")
        XCTAssertNil(Corrections.swappedWord(from: "Ashraf will deploy", to: "Achraf will ship it"))
        XCTAssertNil(Corrections.swappedWord(from: "We need 3 seats", to: "We need 30 seats"))
    }

    func testAINotesFixesAreHiddenFromTheNotesAndFilteredToKnownSpellings() throws {
        let output = "# Renderer plan\n## Summary\nDone.\n<!-- fixes: Ashraf => Achraf; Gratile => Greptile; Bob => Robert; Achraf => Achraf -->\n"
        let analysis = MeetingAnalysis.parse(output)
        XCTAssertEqual(analysis.title, "Renderer plan")
        XCTAssertFalse(analysis.notes.contains("fixes"))
        XCTAssertEqual(analysis.fixes.map(\.heard), ["Ashraf", "Gratile", "Bob"])
        let usable = AppState.usableFixes(analysis.fixes, spellings: ["Achraf", "Greptile"], transcript: "[00:01] Colleagues: Ashraf will check Gratile.")
        XCTAssertEqual(usable.map(\.write), ["Achraf", "Greptile"], "only spellings the user gave, for words in the transcript")
        XCTAssertTrue(OpenRouter.instructions(AnalysisTemplate.defaults[0], suggestFixes: true).contains("<!-- fixes:"))
        XCTAssertFalse(OpenRouter.instructions(AnalysisTemplate.defaults[0]).contains("<!-- fixes:"))
        XCTAssertTrue(OpenRouter.instructions(AnalysisTemplate.defaults[0]).contains("[03:12]"), "notes are asked to cite transcript times")
    }

    func testAnalysisInputKnowsWhoIsWho() {
        var meeting = Meeting(title: "Sync")
        meeting.duration = 120
        var named = TranscriptSegment(start: 10, end: 70, text: "Let’s ship it.", source: "system")
        named.name = "Mohamed"
        meeting.segments = [TranscriptSegment(start: 0, end: 10, text: "Hi.", source: "microphone"), named, TranscriptSegment(start: 70, end: 80, text: "Agreed.", source: "system", voice: 2)]
        let me = Person(name: "Mohamed Achraf Ben Abdallah", aliases: ["Achraf"], isMe: true)
        let cto = Person(name: "Mohamed", role: "CTO")
        let sekri = Person(name: "Achraf Sekri")
        let input = meeting.analysisInput(AnalysisContext(me: me, participants: [cto], guests: 1, people: [me, cto, sekri], terms: ["Greptile"]))
        XCTAssertTrue(input.contains("The recorder (\"You\") is Mohamed Achraf Ben Abdallah, also called Achraf."))
        XCTAssertTrue(input.contains("On the call, as the recorder said: Mohamed (CTO); plus 1 other person."))
        XCTAssertTrue(input.contains("Other people the recorder works with, for spelling and context: Achraf Sekri."))
        XCTAssertTrue(input.contains("Names and terms, spelled as the recorder wants: Greptile."))
        XCTAssertTrue(input.contains("Talk time by speaker: Mohamed 01:00, You 00:10, Colleague 2 00:10."))
        XCTAssertTrue(input.contains("[00:10] Mohamed: Let’s ship it."))
    }

    @MainActor
    func testPeopleArePersistedWithOneRecorderAndRenamesReachTranscripts() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = try AppState(root: root)
        var cto = Person(name: " Mohamed ", aliases: ["Moe", " "])
        state.savePerson(cto)
        state.savePerson(Person(name: "Achraf", isMe: true))
        state.savePerson(Person(name: "Me again", isMe: true))
        XCTAssertEqual(state.people.filter(\.isMe).map(\.name), ["Me again"])
        cto = try XCTUnwrap(state.people.first { $0.name == "Mohamed" })
        XCTAssertEqual(cto.aliases, ["Moe"])
        var meeting = Meeting(title: "Named")
        var line = TranscriptSegment(start: 0, end: 4, text: "Hello", source: "system")
        line.person = cto.id
        line.name = cto.name
        meeting.segments = [line]
        try state.library.save(meeting)
        state.meetings = [meeting]
        cto.name = "Mohamed Ali"
        state.savePerson(cto)
        XCTAssertEqual(state.meetings.first?.segments.first?.speaker, "Mohamed Ali")
        let reloaded = try AppState(root: root)
        XCTAssertEqual(reloaded.people.count, 3)
        XCTAssertEqual(reloaded.me?.name, "Me again")
        reloaded.removePerson(cto.id)
        XCTAssertEqual(try AppState(root: root).people.count, 2)
    }

    @MainActor
    func testUnreadablePeopleFileIsKeptAside() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try MeetingLibrary(root: root)
        try Data("not json".utf8).write(to: root.appendingPathComponent("people.json"))
        let state = try AppState(root: root)
        XCTAssertTrue(state.people.isEmpty)
        XCTAssertEqual(state.error?.contains("people-unreadable.json"), true)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("people-unreadable.json"), encoding: .utf8), "not json")
    }

    func testSpeakerLabelsPreferNamesThenVoices() {
        var line = TranscriptSegment(start: 0, end: 1, text: "Hi", source: "system")
        XCTAssertEqual(line.speaker, "Colleagues")
        line.voice = 2
        XCTAssertEqual(line.speaker, "Colleague 2")
        line.name = "Aziz Amari"
        XCTAssertEqual(line.speaker, "Aziz Amari")
        let mine = TranscriptSegment(start: 0, end: 1, text: "Hi", source: "microphone", voice: 1)
        XCTAssertEqual(mine.speaker, "You")
    }

    func testCitedTimesBecomeLinksInNotesAndAnswers() throws {
        var notes = AttributedString("Ship Friday [03:12, 1:02:03] and [link] [x]")
        MarkdownNotes.linkCitations(in: &notes, playable: true)
        let links = notes.runs.compactMap(\.link).map(\.absoluteString)
        XCTAssertEqual(links, ["ultra-seek://192", "ultra-seek://3723"])
        var still = AttributedString("Ship Friday [03:12]")
        MarkdownNotes.linkCitations(in: &still, playable: false)
        XCTAssertTrue(still.runs.allSatisfy { $0.link == nil })
        let source = AskSource(tag: "M2", meetingID: UUID(), title: "Jamjoom", date: Date())
        XCTAssertEqual(AskAnswer.linked("We agreed on 49 euros [M2 12:34, 15:10].", sources: [source]),
                       "We agreed on 49 euros [M2 12:34](ultra-ask://M2/754), [15:10](ultra-ask://M2/910).")
    }

    @MainActor
    func testOneColleagueOnTheCallNamesEveryMacAudioLineAndLearnsTheirVoice() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = try AppState(root: root)
        let colleague = Person(name: "Daniel Reed")
        state.savePerson(colleague)
        var meeting = Meeting(title: "One on one")
        meeting.participants = [colleague.id]
        meeting.status = .ready
        let sentences = ["We should finish the renderer this week before the demo.", "I will review the pull request tomorrow morning.", "Then we can deploy the new build on Friday afternoon."]
        let (track, spans) = try Self.render(voice: "Daniel", sentences: sentences, to: state.library.folder(meeting.id))
        meeting.segments = spans.enumerated().map { TranscriptSegment(start: $1.0, end: $1.1, text: sentences[$0], source: "system") }
        try state.library.save(meeting)
        state.meetings = [meeting]
        XCTAssertTrue(FileManager.default.fileExists(atPath: track.path))
        let lines = await state.identifyVoices(in: meeting.segments, meetingID: meeting.id)
        XCTAssertEqual(lines.map(\.speaker), Array(repeating: "Daniel Reed", count: 3))
        XCTAssertTrue(lines.allSatisfy { $0.person == colleague.id })
        let learned = try XCTUnwrap(state.people.first { $0.id == colleague.id })
        XCTAssertTrue(learned.hasVoice, "three clear lines over six seconds teach the voice")
        XCTAssertEqual(learned.voiceMeetings, 1)

        var next = Meeting(title: "Two people")
        next.status = .ready
        let other = ["Hello everyone, thanks for joining the call today.", "The budget for the next quarter looks fine to me.", "Let us meet again next week to decide."]
        let mixed = try Self.render(voices: [("Daniel", sentences[0]), ("Samantha", other[0]), ("Daniel", sentences[1]), ("Samantha", other[1]), ("Daniel", sentences[2]), ("Samantha", other[2])], to: state.library.folder(next.id))
        next.segments = mixed.enumerated().map { TranscriptSegment(start: $1.0, end: $1.1, text: "line \($0)", source: "system") }
        try state.library.save(next)
        state.meetings.append(next)
        let identified = await state.identifyVoices(in: next.segments, meetingID: next.id)
        XCTAssertEqual(Set(identified.compactMap(\.voice)).count, 2, "two voices are told apart")
        XCTAssertEqual(identified.enumerated().filter { $0.offset % 2 == 0 }.map(\.element.speaker), Array(repeating: "Daniel Reed", count: 3), "the learned voice is named in a new meeting")
        XCTAssertTrue(identified.enumerated().filter { $0.offset % 2 == 1 }.allSatisfy { $0.element.person == nil })
    }

    /// Renders sentences with `say` into one 48 kHz system track and returns the span of each sentence.
    static func render(voice: String, sentences: [String], to folder: URL) throws -> (URL, [(Double, Double)]) {
        let spans = try render(voices: sentences.map { (voice, $0) }, to: folder)
        return (folder.appendingPathComponent("system.caf"), spans)
    }
    static func render(voices: [(String, String)], to folder: URL) throws -> [(Double, Double)] {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/say") else { throw XCTSkip("say is not available") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
        let output = try AVAudioFile(forWriting: folder.appendingPathComponent("system.caf"), settings: format.settings)
        var spans: [(Double, Double)] = []
        var cursor = 0.0
        for (voice, text) in voices {
            let clip = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).aiff")
            defer { try? FileManager.default.removeItem(at: clip) }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            process.arguments = ["-v", voice, "-o", clip.path, text]
            try process.run()
            process.waitUntilExit()
            let samples = try VoiceAudio.samples(url: clip, from: 0, to: 60)
            let upsampled = samples.flatMap { Array(repeating: $0, count: 3) }
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(upsampled.count + 24000)))
            buffer.frameLength = buffer.frameCapacity
            for frame in 0..<Int(buffer.frameLength) { buffer.floatChannelData?[0][frame] = frame < upsampled.count ? upsampled[frame] : 0 }
            try output.write(from: buffer)
            let length = Double(upsampled.count) / 48000
            spans.append((cursor, cursor + length))
            cursor += Double(buffer.frameLength) / 48000
        }
        return spans
    }
}
