import Foundation
import XCTest
@testable import UltraTranscribe

final class CallWatcherTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private let slack = CallApp.slack
    private func at(_ seconds: Double) -> Date { t0.addingTimeInterval(seconds) }
    private func activity(input: Bool, output: Bool) -> [CallApp: CallActivity] {
        [slack: CallActivity(input: input, output: output)]
    }

    func testMutedCallKeepsRecording() {
        var detector = CallEndDetector(start: t0)
        XCTAssertEqual(detector.tick(now: at(1), calls: activity(input: true, output: true), speech: true), .keepRecording)
        for second in stride(from: 2.0, through: 600, by: 1) {
            XCTAssertEqual(detector.tick(now: at(second), calls: activity(input: false, output: true), speech: false), .keepRecording)
        }
    }

    func testHangUpEndsAfterTheGraceNotBefore() {
        var detector = CallEndDetector(start: t0)
        _ = detector.tick(now: at(1), calls: activity(input: true, output: true), speech: true)
        XCTAssertEqual(detector.tick(now: at(10), calls: [:], speech: true), .keepRecording)
        XCTAssertEqual(detector.tick(now: at(21.9), calls: [:], speech: true), .keepRecording)
        XCTAssertEqual(detector.tick(now: at(22), calls: [:], speech: true), .callEnded(slack))
        XCTAssertEqual(detector.tick(now: at(23), calls: [:], speech: true), .keepRecording, "Reported once")
    }

    func testDeviceSwitchBlipShorterThanTheGraceIsIgnored() {
        var detector = CallEndDetector(start: t0)
        _ = detector.tick(now: at(1), calls: activity(input: true, output: true), speech: true)
        XCTAssertEqual(detector.tick(now: at(5), calls: activity(input: false, output: false), speech: false), .keepRecording)
        XCTAssertEqual(detector.tick(now: at(15), calls: activity(input: false, output: false), speech: false), .keepRecording)
        XCTAssertEqual(detector.tick(now: at(16), calls: activity(input: true, output: true), speech: true), .keepRecording)
        XCTAssertEqual(detector.tick(now: at(20), calls: [:], speech: false), .keepRecording, "A later gap starts its own grace")
        XCTAssertEqual(detector.tick(now: at(32), calls: [:], speech: false), .callEnded(slack))
    }

    func testSilenceEndsARecordingWithoutACall() {
        var detector = CallEndDetector(start: t0, grace: 12, silence: 60)
        XCTAssertEqual(detector.tick(now: at(30), calls: [:], speech: true), .keepRecording)
        XCTAssertEqual(detector.tick(now: at(89), calls: [:], speech: false), .keepRecording)
        XCTAssertEqual(detector.tick(now: at(90), calls: [:], speech: false), .silent)
        let zoomPlaying = [CallApp(name: "Zoom", bundleID: "us.zoom.xos"): CallActivity(input: false, output: true)]
        var playing = CallEndDetector(start: t0, grace: 12, silence: 60)
        XCTAssertEqual(playing.tick(now: at(500), calls: zoomPlaying, speech: false), .keepRecording, "Silence never counts while a call app is active")
    }

    func testRecordingWithoutACallAppNeverEndsByCallLogic() {
        var detector = CallEndDetector(start: t0)
        let browserPlaying = [CallApp(name: "Google Chrome", bundleID: "com.google.Chrome"): CallActivity(input: false, output: true)]
        XCTAssertEqual(detector.tick(now: at(5), calls: browserPlaying, speech: true), .keepRecording)
        for second in stride(from: 10.0, through: 300, by: 10) {
            XCTAssertEqual(detector.tick(now: at(second), calls: [:], speech: true), .keepRecording)
        }
        XCTAssertTrue(detector.remembered.isEmpty, "Only an app that used the microphone is followed")
    }

    func testCallAppsMatchHelpersByPrefix() {
        XCTAssertEqual(CallApp.owner(of: "com.tinyspeck.slackmacgap.helper", safariRunning: false), .slack)
        XCTAssertEqual(CallApp.owner(of: "com.tinyspeck.slackmacgap", safariRunning: false), .slack)
        XCTAssertEqual(CallApp.owner(of: "com.google.Chrome.helper", safariRunning: false)?.name, "Google Chrome")
        XCTAssertEqual(CallApp.owner(of: "com.microsoft.teams2.helper", safariRunning: false)?.bundleID, "com.microsoft.teams2")
        XCTAssertEqual(CallApp.owner(of: "com.microsoft.teams", safariRunning: false)?.bundleID, "com.microsoft.teams")
        XCTAssertNil(CallApp.owner(of: "com.tinyspeck.slackmacgapx", safariRunning: false), "A prefix only counts at a dot")
        XCTAssertNil(CallApp.owner(of: "com.apple.Music", safariRunning: true))
        XCTAssertEqual(CallApp.owner(of: "com.apple.WebKit.GPU", safariRunning: true), .safari)
        XCTAssertNil(CallApp.owner(of: "com.apple.WebKit.GPU", safariRunning: false))
    }

    // Labels as TreeWalk emits them, shaped after Slack's web client read on Windows (anomalyco/hex#859):
    // tile id huddle-grid-gridcell-[self_]<user>, class p-huddle_peer_tile, "View <name>'s profile",
    // and the active speaker overlay class. Not yet confirmed against Slack for Mac.
    private func tile(_ user: String, _ name: String, talking: Bool = false) -> [String] {
        ["dom#huddle-grid-gridcell-\(user)", "dom.p-huddle_peer_tile", "View \(name)'s profile", "Muted"]
            + (talking ? ["dom.p-huddle_peer_tile__overlay", "dom.p-huddle_peer_tile__overlay--active_speaker"] : [])
            + ["dom/"]
    }

    func testSlackHuddleParsesTilesSpeakerAndMe() {
        let labels = tile("self_U01", "Achraf") + tile("U02", "Ana Ruiz", talking: true) + tile("U03", "Sami Ben Ali")
        XCTAssertEqual(SlackHuddle.parse(labels: labels),
                       SlackHuddleState(participants: ["Achraf", "Ana Ruiz", "Sami Ben Ali"], speaking: ["Ana Ruiz"], me: "Achraf"))
    }

    func testSlackHuddleAcceptsSpokenLabelsAndCurlyApostrophes() {
        let labels = ["dom.p-huddle_peer_tile", "View Léa O\u{2019}Neil\u{2019}s profile", "dom/",
                      "dom.p-huddle_peer_tile", "Omar Haddad, speaking", "dom/"]
        XCTAssertEqual(SlackHuddle.parse(labels: labels),
                       SlackHuddleState(participants: ["Léa O\u{2019}Neil", "Omar Haddad"], speaking: ["Omar Haddad"], me: nil))
    }

    func testSlackHuddleIgnoresTextOutsideTilesAndReturnsNilWithoutOne() {
        XCTAssertNil(SlackHuddle.parse(labels: []))
        XCTAssertNil(SlackHuddle.parse(labels: ["View Bob's profile", "Bob is speaking at the offsite", "dom/"]))
        XCTAssertNil(SlackHuddle.parse(labels: ["dom#huddle-grid-gridcell-U9", "Muted", "dom/"]), "A tile without a name is dropped")
    }

    func testSamplerNamesTheMarkedSpeakerForMostOfTheLine() {
        let sampler = SlackHuddleSampler(read: { nil }, trusted: { false })
        let everyone = ["Achraf", "Ana Ruiz", "Sami"]
        for second in 0..<10 {
            let speaking = second < 6 ? ["Ana Ruiz", "Achraf"] : ["Sami"]
            sampler.record(SlackHuddleState(participants: everyone, speaking: speaking, me: "Achraf"), at: Double(second))
        }
        XCTAssertEqual(sampler.name(for: 1, end: 5, excluding: []), "Ana Ruiz", "Me marked at the same time does not count")
        XCTAssertEqual(sampler.name(for: 7, end: 9, excluding: []), "Sami")
        XCTAssertNil(sampler.name(for: 4, end: 8, excluding: []), "Two people for half each is no one")
        XCTAssertNil(sampler.name(for: 30, end: 40, excluding: []), "A reading holds two seconds at most")
    }

    func testSamplerNamesTheOnlyOtherParticipant() {
        let sampler = SlackHuddleSampler(read: { nil }, trusted: { false })
        sampler.record(SlackHuddleState(participants: ["Achraf", "Ana Ruiz"], speaking: [], me: nil), at: 0)
        XCTAssertNil(sampler.name(for: 1, end: 3, excluding: []), "Without knowing who I am there are two others")
        XCTAssertEqual(sampler.name(for: 1, end: 3, excluding: ["achraf "]), "Ana Ruiz")
        sampler.record(SlackHuddleState(participants: ["Achraf", "Ana Ruiz", "Sami"], speaking: [], me: "Achraf"), at: 60)
        XCTAssertNil(sampler.name(for: 1, end: 3, excluding: []), "Someone joining later makes it a group call")
        XCTAssertEqual(sampler.participants, ["Achraf", "Ana Ruiz", "Sami"])
    }

    func testSamplerDoesNotStartWithoutPermission() {
        let sampler = SlackHuddleSampler(read: { SlackHuddleState(participants: ["X"], speaking: [], me: nil) }, trusted: { false })
        sampler.start { 0 }
        sampler.stop()
        XCTAssertTrue(sampler.timeline.isEmpty)
    }
}
