import AVFoundation
import Foundation
import XCTest
@testable import UltraTranscribe

final class VoiceprintTests: XCTestCase {
    private static let cache = FileManager.default.temporaryDirectory
        .appendingPathComponent("VoiceprintTests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)

    override class func tearDown() {
        try? FileManager.default.removeItem(at: cache)
        super.tearDown()
    }

    private static let english = [
        "The quarterly budget review is scheduled for next Tuesday afternoon in the main room.",
        "Please send me the updated slides before the client call so I can check the numbers.",
        "We should hire two more engineers to finish the mobile release on time this spring.",
        "I think the new pricing page converts better, but we need another week of data first."
    ]
    private static let arabic = [
        "سنراجع الميزانية الفصلية يوم الثلاثاء القادم بعد الظهر في القاعة الرئيسية.",
        "أرسل لي الشرائح المحدثة قبل مكالمة العميل حتى أتحقق من الأرقام.",
        "يجب أن نوظف مهندسين اثنين لإنهاء إصدار التطبيق في الوقت المحدد.",
        "أعتقد أن صفحة الأسعار الجديدة أفضل لكننا نحتاج أسبوعا آخر من البيانات."
    ]

    // MARK: Fbank

    func testFbankMatchesKaldiReference() {
        let signal: [Float] = (0..<16000).map { n in
            let t = Double(n) / 16000
            return Float(0.3 * sin(2 * .pi * 220 * t) + 0.1 * sin(2 * .pi * 1234 * t)
                         + 0.05 * (Double((n * 7919) % 1000) / 1000 - 0.5))
        }
        let f = Fbank.compute(signal)
        XCTAssertEqual(f.count, 98 * 80)
        // Reference values from Kaldi's compute-fbank-feats, as pinned by Cicada.
        let expected: [(frame: Int, bins: [Float])] = [(0, [14.668, 16.6069, 12.7853, 20.1031]),
                                                       (97, [13.7549, 16.6393, 14.6429, 20.1246])]
        for e in expected {
            for (b, v) in zip([0, 10, 40, 79], e.bins) {
                XCTAssertEqual(f[e.frame * 80 + b], v, accuracy: 0.01, "frame \(e.frame) bin \(b)")
            }
        }
        XCTAssertEqual(f.reduce(0, +) / Float(f.count), 16.1517, accuracy: 0.01)
        XCTAssertTrue(Fbank.compute([Float](repeating: 0.1, count: 399)).isEmpty)
    }

    // MARK: Model on synthetic speech

    func testSameVoiceScoresClearlyAboveDifferentVoices() throws {
        let model = try Voiceprints.load(cacheDirectory: Self.cache)
        var prints: [String: [[Float]]] = [:]
        var seconds = 0.0, elapsed = 0.0, lines = 0
        for (voice, texts) in [("Samantha", Self.english), ("Daniel", Self.english), ("Fred", Self.english), ("Majed", Self.arabic)] {
            for text in texts.prefix(3) {
                let samples = try speak(voice, text)
                let start = Date()
                let voiceprint = try XCTUnwrap(model.embed(samples), "\(voice) gave no voiceprint")
                elapsed += Date().timeIntervalSince(start)
                seconds += Double(samples.count) / 16000
                lines += 1
                XCTAssertEqual(voiceprint.count, 256)
                XCTAssertEqual(voiceprint.reduce(0) { $0 + $1 * $1 }, 1, accuracy: 0.001)
                prints[voice, default: []].append(voiceprint)
            }
        }
        var same: [Float] = [], different: [Float] = []
        let voices = prints.keys.sorted()
        for (a, va) in voices.enumerated() {
            for (b, vb) in voices.enumerated() where b >= a {
                for (i, x) in prints[va, default: []].enumerated() {
                    for (j, y) in prints[vb, default: []].enumerated() where a != b || j > i {
                        let s = try XCTUnwrap(SpeakerEmbedding.cosine(x, y))
                        if a == b { same.append(s) } else { different.append(s) }
                    }
                }
            }
        }
        let minSame = try XCTUnwrap(same.min()), maxDifferent = try XCTUnwrap(different.max())
        print(String(format: "voiceprint: same voice %.3f to %.3f (mean %.3f); different voices %.3f to %.3f (mean %.3f); %.0f ms per line, %.1f s audio per line",
                     minSame, same.max() ?? 0, same.reduce(0, +) / Float(same.count),
                     different.min() ?? 0, maxDifferent, different.reduce(0, +) / Float(different.count),
                     elapsed / Double(lines) * 1000, seconds / Double(lines)))
        XCTAssertGreaterThan(minSame, maxDifferent + 0.1)
        XCTAssertGreaterThanOrEqual(minSame, VoiceGrouping.sameVoice)
        XCTAssertLessThan(maxDifferent, VoiceGrouping.sameVoice)
        XCTAssertNil(model.embed([Float](repeating: 0.1, count: 7_999)))
    }

    func testGroupingFindsEachVoiceInAMeeting() throws {
        let model = try Voiceprints.load(cacheDirectory: Self.cache)
        let script = [("Samantha", 0), ("Daniel", 0), ("Majed", 0), ("Daniel", 1), ("Samantha", 1),
                      ("Majed", 1), ("Samantha", 2), ("Daniel", 2), ("Majed", 2)]
        let samples = try script.map { voice, line in
            let audio = try speak(voice, (voice == "Majed" ? Self.arabic : Self.english)[line])
            return VoiceSample(embedding: model.embed(audio), duration: Double(audio.count) / 16000)
        }
        XCTAssertEqual(VoiceGrouping.group(samples, maxVoices: nil), [0, 1, 2, 1, 0, 2, 0, 1, 2])
        XCTAssertEqual(VoiceGrouping.group(samples, maxVoices: 3), [0, 1, 2, 1, 0, 2, 0, 1, 2])

        let two = VoiceGrouping.group(samples, maxVoices: 2)
        XCTAssertEqual(Set(two.compactMap { $0 }).count, 2)
        XCTAssertFalse(two.contains(nil))
        for voice in ["Samantha", "Daniel", "Majed"] {
            let labels = Set(script.indices.filter { script[$0].0 == voice }.map { two[$0] })
            XCTAssertEqual(labels.count, 1, "\(voice) was split across voices: \(two)")
        }
        XCTAssertEqual(VoiceGrouping.group(samples, maxVoices: 1), Array(repeating: 0, count: 9))
    }

    func testMatchingFindsTheEnrolledPerson() throws {
        let model = try Voiceprints.load(cacheDirectory: Self.cache)
        var profiles: [(id: UUID, embedding: [Float])] = []
        var probes: [UUID: [Float]] = [:]
        for voice in ["Samantha", "Daniel", "Fred"] {
            let clips = try Self.english.prefix(3).map { text -> (embedding: [Float], duration: Double) in
                let audio = try speak(voice, text)
                return (try XCTUnwrap(model.embed(audio)), Double(audio.count) / 16000)
            }
            let id = UUID()
            profiles.append((id, try XCTUnwrap(VoiceEnrollment.centroid(of: clips))))
            probes[id] = try XCTUnwrap(model.embed(speak(voice, Self.english[3])))
        }
        for (id, probe) in probes {
            let match = try XCTUnwrap(VoiceMatching.match(probe, candidates: profiles))
            XCTAssertEqual(match.id, id)
            print(String(format: "voiceprint: profile match %.3f (%@)", match.similarity, "\(match.kind)"))
        }
        let ids = profiles.map(\.id)
        let assigned = VoiceMatching.assign(centroids: ids.compactMap { probes[$0] }, candidates: profiles)
        XCTAssertEqual(assigned.keys.sorted().map { assigned[$0]?.id }, ids)
    }

    // MARK: Grouping and matching rules

    func testGroupingAnchorsOnLongLinesAndPlacesShortOnes() {
        let samples = [VoiceSample(embedding: unit(0, noise: 0.01), duration: 1),
                       VoiceSample(embedding: unit(0), duration: 3),
                       VoiceSample(embedding: unit(1), duration: 3),
                       VoiceSample(embedding: unit(2), duration: 1),
                       VoiceSample(embedding: unit(0, noise: 0.02), duration: 3),
                       VoiceSample(embedding: nil, duration: 3),
                       VoiceSample(embedding: unit(1, noise: 0.02), duration: 2.5)]
        XCTAssertEqual(VoiceGrouping.group(samples, maxVoices: nil), [0, 0, 1, nil, 0, nil, 1])
        XCTAssertEqual(VoiceGrouping.group(samples, maxVoices: 1), Array(repeating: 0, count: 7))
        XCTAssertEqual(VoiceGrouping.group([VoiceSample(embedding: nil, duration: 0)], maxVoices: 1), [nil])

        let three = (0..<3).map { VoiceSample(embedding: unit($0), duration: 3) }
        XCTAssertEqual(VoiceGrouping.group(three, maxVoices: nil), [0, 1, 2])
        XCTAssertEqual(Set(VoiceGrouping.group(three, maxVoices: 2).compactMap { $0 }).count, 2)
    }

    func testMatchingRefusesAmbiguousAndDistantProfiles() throws {
        let x = UUID(), y = UUID()
        let candidates = [(id: x, embedding: plane(0)), (id: y, embedding: plane(90))]
        let clear = try XCTUnwrap(VoiceMatching.match(plane(10), candidates: candidates))
        XCTAssertEqual(clear.id, x)
        XCTAssertEqual(clear.kind, .confident)

        let close = [(id: x, embedding: plane(0)), (id: y, embedding: plane(12))]
        XCTAssertEqual(VoiceMatching.match(plane(5), candidates: close)?.kind, .suggested)
        XCTAssertEqual(VoiceMatching.match(plane(47), candidates: candidates)?.kind, .suggested)
        XCTAssertNil(VoiceMatching.match(plane(45), candidates: [(id: x, embedding: plane(-45))]))

        let assigned = VoiceMatching.assign(centroids: [plane(0), plane(45)], candidates: candidates)
        XCTAssertEqual(assigned[0]?.id, x)
        XCTAssertEqual(assigned[0]?.kind, .confident)
        XCTAssertEqual(assigned[1]?.id, y)
        XCTAssertEqual(assigned[1]?.kind, .suggested)
    }

    func testEnrollmentNeedsThreeClipsAndSixSeconds() throws {
        XCTAssertNil(VoiceEnrollment.centroid(of: [(unit(0), 10), (unit(0), 10)]))
        XCTAssertNil(VoiceEnrollment.centroid(of: [(unit(0), 1.9), (unit(0), 1.9), (unit(0), 1.9)]))
        XCTAssertNil(VoiceEnrollment.centroid(of: [(unit(0), 5), (unit(0), 5), ([], 5)]))
        let centroid = try XCTUnwrap(VoiceEnrollment.centroid(of: [(unit(0), 2), (unit(0, noise: 0.01), 2), (unit(0), 2)]))
        XCTAssertEqual(centroid.reduce(0) { $0 + $1 * $1 }, 1, accuracy: 0.001)
    }

    // MARK: Audio and cache

    func testReadsASpanOfStereoFloatCaf() throws {
        let url = Self.cache.appendingPathComponent("stereo-\(UUID().uuidString).caf")
        try FileManager.default.createDirectory(at: Self.cache, withIntermediateDirectories: true)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000 * 5))
            buffer.frameLength = 48000 * 5
            let channels = try XCTUnwrap(buffer.floatChannelData)
            // Silence for 2 s, then a tone on the right channel only, so seeking and downmixing both show.
            for n in 0..<Int(buffer.frameLength) {
                channels[0][n] = 0
                channels[1][n] = n < 96000 ? 0 : Float(0.5 * sin(2 * Double.pi * 440 * Double(n) / 48000))
            }
            try file.write(from: buffer)
        }
        let span = try VoiceAudio.samples(url: url, from: 1.0, to: 3.5)
        XCTAssertEqual(Double(span.count) / 16000, 2.5, accuracy: 0.05)
        XCTAssertLessThan(rms(span.prefix(14000)), 0.001)
        XCTAssertGreaterThan(rms(span.suffix(16000)), 0.05)

        XCTAssertEqual(Double(try VoiceAudio.samples(url: url, from: 4, to: 10).count) / 16000, 1, accuracy: 0.05)
        XCTAssertTrue(try VoiceAudio.samples(url: url, from: 6, to: 7).isEmpty)
    }

    func testModelCacheIsReusedAndRebuiltWhenBroken() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("VoiceprintCache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let compiled = dir.appendingPathComponent("SpeakerEmbedding.mlmodelc", isDirectory: true)
        try FileManager.default.createDirectory(at: compiled, withIntermediateDirectories: true)
        try Data("not a model".utf8).write(to: compiled.appendingPathComponent("model.mil"))

        let tone: [Float] = (0..<32000).map { Float(0.2 * sin(2 * Double.pi * 180 * Double($0) / 16000)) }
        XCTAssertNotNil(try Voiceprints.load(cacheDirectory: dir).embed(tone))
        let built = try FileManager.default.attributesOfItem(atPath: compiled.path)[.creationDate] as? Date
        XCTAssertNotNil(try Voiceprints.load(cacheDirectory: dir).embed(tone))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: compiled.path)[.creationDate] as? Date, built)
    }

    // MARK: Helpers

    private func speak(_ voice: String, _ text: String) throws -> [Float] {
        let say = URL(fileURLWithPath: "/usr/bin/say")
        guard FileManager.default.isExecutableFile(atPath: say.path) else { throw XCTSkip("/usr/bin/say is not available") }
        try FileManager.default.createDirectory(at: Self.cache, withIntermediateDirectories: true)
        let url = Self.cache.appendingPathComponent("\(voice)-\(UUID().uuidString).aiff")
        let process = Process()
        process.executableURL = say
        process.arguments = ["-v", voice, "-o", url.path, text]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw XCTSkip("The \(voice) voice is not installed") }
        return try VoiceAudio.samples(url: url, from: 0, to: 600)
    }

    private func unit(_ i: Int, noise: Float = 0) -> [Float] {
        var v = [Float](repeating: noise, count: 256)
        v[i] = 1
        return SpeakerEmbedding.normalized(v) ?? v
    }

    /// A unit vector at `degrees` in the plane of the first two axes, so cosines are known exactly.
    private func plane(_ degrees: Double) -> [Float] {
        var v = [Float](repeating: 0, count: 256)
        v[0] = Float(cos(degrees * .pi / 180))
        v[1] = Float(sin(degrees * .pi / 180))
        return v
    }

    private func rms<S: Collection>(_ samples: S) -> Float where S.Element == Float {
        (samples.reduce(0) { $0 + $1 * $1 } / Float(max(1, samples.count))).squareRoot()
    }
}
