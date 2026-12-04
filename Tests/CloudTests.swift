import AVFoundation
import XCTest
@testable import UltraTranscribe

final class CloudTests: XCTestCase {
    func testStreamedTextReadsEveryProviderShape() {
        let anthropic = """
        event: content_block_start
        data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"# Renderer"}}

        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":" plan"}}

        data: {"type":"message_delta","delta":{"stop_reason":"end_turn"}}
        """
        XCTAssertEqual(Superwhisper.streamedText(anthropic), "# Renderer plan")
        let gemini = """
        data: {"candidates":[{"content":{"parts":[{"text":"Hello"}],"role":"model"},"index":0}]}

        data: {"candidates":[{"content":{"parts":[{"text":" there","thoughtSignature":"abc"},{"text":""}],"role":"model"},"finishReason":"STOP","index":0}],"usageMetadata":{"totalTokenCount":3}}
        """
        XCTAssertEqual(Superwhisper.streamedText(gemini), "Hello there")
        let openAI = """
        data: {"choices":[{"index":0,"delta":{"role":"assistant","content":""}}]}

        data: {"choices":[{"index":0,"delta":{"content":"Hi"}}]}

        data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}

        data: [DONE]
        """
        XCTAssertEqual(Superwhisper.streamedText(openAI), "Hi")
        XCTAssertEqual(Superwhisper.streamedText(#"{"content":[{"type":"text","text":"Plain answer"}]}"#), "Plain answer")
    }

    func testScribeWordsBecomeLinesPerVoiceWithLanguageAndConfidence() throws {
        let json = """
        {"language_code":"ara","words":[
          {"text":"Hi","start":0.0,"end":0.2,"type":"word","speaker_id":"speaker_0","logprob":0},
          {"text":" ","start":0.2,"end":0.3,"type":"spacing","speaker_id":"speaker_0"},
          {"text":"team.","start":0.3,"end":0.6,"type":"word","speaker_id":"speaker_0","logprob":0},
          {"text":"(laughter)","start":0.6,"end":0.9,"type":"audio_event","speaker_id":"speaker_0"},
          {"text":"مرحبا","start":1.0,"end":1.5,"type":"word","speaker_id":"speaker_1","logprob":-0.7},
          {"text":" ","start":1.5,"end":1.6,"type":"spacing","speaker_id":"speaker_1"},
          {"text":"يا","start":1.6,"end":1.8,"type":"word","speaker_id":"speaker_1","logprob":-0.7},
          {"text":"Later","start":5.0,"end":5.4,"type":"word","speaker_id":"speaker_0","logprob":0}
        ]}
        """
        let transcript = try JSONDecoder().decode(ScribeTranscript.self, from: Data(json.utf8))
        let lines = Scribe.lines(transcript, source: "system", chosen: ["English", "Arabic"])
        XCTAssertEqual(lines.map(\.text), ["Hi team.", "مرحبا يا", "Later"])
        XCTAssertEqual(lines.map(\.voice), [nil, nil, nil], "Scribe's speaker numbers only split lines")
        XCTAssertEqual(lines.map(\.speaker), ["Colleagues", "Colleagues", "Colleagues"])
        XCTAssertEqual(lines.map(\.language), ["English", "Arabic", "English"])
        XCTAssertEqual(lines[0].confidence, 1)
        XCTAssertEqual(lines[1].confidence ?? 0, 0.497, accuracy: 0.001)
        XCTAssertTrue(lines[1].isUncertain)
        XCTAssertEqual(lines[1].start, 1.0)
        XCTAssertEqual(lines[1].end, 1.8)
    }

    func testASentenceInAnotherScriptStartsANewLine() throws {
        let json = """
        {"language_code":"ara","words":[
          {"text":"Ready","start":0.0,"end":0.3,"type":"word","speaker_id":"speaker_0"},
          {"text":" ","start":0.3,"end":0.35,"type":"spacing","speaker_id":"speaker_0"},
          {"text":"now.","start":0.35,"end":0.6,"type":"word","speaker_id":"speaker_0"},
          {"text":" ","start":0.6,"end":0.7,"type":"spacing","speaker_id":"speaker_0"},
          {"text":"ممتاز","start":0.7,"end":1.1,"type":"word","speaker_id":"speaker_0"},
          {"text":" ","start":1.1,"end":1.2,"type":"spacing","speaker_id":"speaker_0"},
          {"text":"OK","start":1.2,"end":1.4,"type":"word","speaker_id":"speaker_0"}
        ]}
        """
        let lines = Scribe.lines(try JSONDecoder().decode(ScribeTranscript.self, from: Data(json.utf8)), source: "system", chosen: ["English", "Arabic"])
        XCTAssertEqual(lines.map(\.text), ["Ready now.", "ممتاز OK"], "a switch mid-sentence stays on the line")
        XCTAssertEqual(lines.map(\.language), ["English", "Arabic"])
        XCTAssertEqual(Scribe.language(of: "Nous allons livrer la version vendredi prochain.", detected: "ara", chosen: ["English", "French", "Arabic"]), "French")
        XCTAssertEqual(Scribe.language(of: "We will ship the build next Friday.", detected: "ara", chosen: ["English", "French", "Arabic"]), "English")
    }

    func testOneVoiceKeepsThePlainSpeakerName() throws {
        let json = #"{"language_code":"eng","words":[{"text":"Hello","start":0,"end":0.4,"type":"word","speaker_id":"speaker_0"}]}"#
        let lines = Scribe.lines(try JSONDecoder().decode(ScribeTranscript.self, from: Data(json.utf8)), source: "microphone", chosen: [])
        XCTAssertEqual(lines.first?.voice, nil)
        XCTAssertEqual(lines.first?.speaker, "You")
        XCTAssertEqual(lines.first?.language, "English")
        XCTAssertNil(lines.first?.confidence)
        XCTAssertEqual(Scribe.lines(ScribeTranscript(languageCode: nil, words: []), source: "system", chosen: []).count, 0)
    }

    func testLanguageHintFollowsTheChosenLanguages() {
        XCTAssertEqual(Scribe.languageHint(["English", "Arabic"]), "ara")
        XCTAssertEqual(Scribe.languageHint(["French"]), "fra")
        XCTAssertNil(Scribe.languageHint(["English", "French"]))
        XCTAssertNil(Scribe.languageHint([]))
    }

    func testMicrophoneEchoOfMacAudioIsDropped() {
        let segments = [
            TranscriptSegment(start: 0, end: 3, text: "We ship the renderer on Friday.", source: "system"),
            TranscriptSegment(start: 0.2, end: 3.1, text: "we ship the renderer on friday", source: "microphone"),
            TranscriptSegment(start: 4, end: 6, text: "Sounds good, I will review it.", source: "microphone")
        ]
        XCTAssertEqual(Scribe.withoutEcho(segments).map(\.text), ["We ship the renderer on Friday.", "Sounds good, I will review it."])
    }

    func testOlderPreferencesAndTranscriptsDecodeWithDefaults() throws {
        let preferences = try JSONDecoder().decode(Preferences.self, from: Data(#"{"model":"best","openRouterModel":"openrouter/free"}"#.utf8))
        XCTAssertEqual(preferences.analysisProvider, .openRouter)
        XCTAssertEqual(preferences.superwhisperModel, "claude-haiku-5-5")
        XCTAssertFalse(preferences.cloudConnected)
        XCTAssertEqual(preferences.analysisModel, "openrouter/free")
        var cloud = Preferences()
        cloud.mode = .superwhisper
        cloud.cloudConnected = true
        let decoded = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(cloud))
        XCTAssertEqual(decoded, cloud)
        XCTAssertEqual(decoded.analysisModelName, "Haiku 5.5")
        let line = try JSONDecoder().decode(TranscriptSegment.self, from: Data(#"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","start":0,"end":1,"text":"Hi","source":"system"}"#.utf8))
        XCTAssertNil(line.voice)
        XCTAssertEqual(line.speaker, "Colleagues")
    }

    func testTracksPreferTheOriginalOverItsCompressedCopy() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["system.caf", "system.flac", "microphone.flac", "meeting.json"] { try Data().write(to: folder.appendingPathComponent(name)) }
        XCTAssertEqual(MeetingLibrary.tracks(in: folder).map(\.url.lastPathComponent), ["microphone.flac", "system.caf"])
    }

    func testSpeechClipIsMonoSixteenKilohertzAAC() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("system.caf")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        do {
            let file = try AVAudioFile(forWriting: source, settings: format.settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 96000))
            buffer.frameLength = 96000
            for channel in 0..<2 { for frame in 0..<96000 { buffer.floatChannelData?[channel][frame] = sin(Float(frame) * 0.05) * 0.3 } }
            try file.write(from: buffer)
        }
        let clip = folder.appendingPathComponent("system.m4a")
        try AudioImport.speechClip(source: source, destination: clip)
        let output = try AVAudioFile(forReading: clip)
        XCTAssertEqual(output.fileFormat.channelCount, 1)
        XCTAssertEqual(output.fileFormat.sampleRate, 16000)
        XCTAssertEqual(Double(output.length) / output.fileFormat.sampleRate, 2, accuracy: 0.1)
    }

    @MainActor
    func testCloudWorkWithoutCredentialsPointsToCloudSettings() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try MeetingLibrary(root: root)
        var meeting = Meeting(title: "Cloud")
        meeting.status = .interrupted
        meeting.model = .scribe
        meeting.segments = [TranscriptSegment(start: 0, end: 1, text: "Hello", source: "system")]
        try library.save(meeting)
        let state = try AppState(root: root)
        state.readKey = { "" }
        state.readCloud = { nil }
        state.preferences.mode = .superwhisper
        XCTAssertFalse(state.engine.ready(.scribe))
        state.analyze(meeting.id)
        XCTAssertEqual(state.analysisFailure?.message.contains("Settings → Mode"), true)
        XCTAssertNil(state.analyzingID)
        await state.process(meeting.id)
        XCTAssertEqual(state.meetings.first?.status, .interrupted)
        XCTAssertEqual(state.meetings.first?.error?.contains("Connect Superwhisper in Settings → Mode"), true)
        state.engine.cloudConnected = true
        XCTAssertTrue(state.engine.ready(.scribe))
    }
}
