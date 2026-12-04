import AppKit
import Foundation

/// Calls, Slack huddles, the calendar, the export folder and commands from the `ultra` tool.
extension AppState {
    static let commandNotification = Notification.Name("tn.achraf.ultratranscribe.command")

    // MARK: Calls

    /// Watches which apps use the microphone only while an option needs it. The watcher is event-driven, so it costs
    /// nothing between calls.
    func applyCallWatching() {
        guard Notifier.available else { return }
        if preferences.detectCalls || preferences.stopWhenCallEnds || preferences.slackNames {
            calls.onChange = { [weak self] in self?.callsChanged() }
            calls.start()
        } else {
            calls.stop()
        }
    }
    func callsChanged() {
        let listening = Set(calls.calls.filter { $0.value.input }.map(\.key))
        offeredCalls.formIntersection(listening)
        guard activeID == nil, !starting, preferences.detectCalls else { return }
        for app in listening.subtracting(offeredCalls) {
            offeredCalls.insert(app)
            Notifier.post(id: "call-\(app.bundleID)", title: "\(app.name) is in a call", body: "Record it with Ultra Transcribe?", info: ["call": app.name], category: Notifier.callCategory)
        }
    }
    /// Starts deciding when the call ends, once per recording. Ticks once a second, only while recording.
    func beginCallTracking(startedAt date: Date) {
        callEnd = CallEndDetector(start: date)
        endingCall = nil
        callTimer?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickCallEnd() }
        }
        RunLoop.main.add(timer, forMode: .common)
        callTimer = timer
    }
    func endCallTracking() {
        recordingClockFeed = nil
        callTimer?.invalidate()
        callTimer = nil
        callEnd = nil
        endingCall = nil
    }
    private func tickCallEnd() {
        recordingClockFeed?.seconds = recorder.duration
        recordingClockFeed?.paused = recorder.paused
        guard activeID != nil, !recorder.paused, preferences.stopWhenCallEnds, var detector = callEnd else { return }
        let speech = recorder.levels.youSilence < 3 || recorder.levels.colleaguesSilence < 3
        if let ending = endingCall {
            // The call reconnected or someone spoke again: the countdown is off and the call is watched afresh.
            let resumed = speech || calls.calls.values.contains { $0.input }
            if resumed { keepRecording(); return }
            if Date() >= ending.at { endingCall = nil; stopRecording(showAfter: false) }
            return
        }
        let decision = detector.tick(now: Date(), calls: calls.calls, speech: speech)
        callEnd = detector
        let reason: String
        switch decision {
        case .keepRecording: return
        case .callEnded(let app): reason = "The \(app.name) call ended."
        case .silent: reason = "Nobody has spoken for 15 minutes."
        }
        endingCall = (name: reason, at: Date().addingTimeInterval(10))
        Notifier.post(id: "ending", title: "Recording stops in 10 seconds", body: reason, info: ["ending": "1"], category: Notifier.endingCategory)
    }
    /// The user wants to keep going: the call is watched afresh, so the next hang-up or silence counts again.
    func keepRecording() {
        guard activeID != nil else { return }
        endingCall = nil
        callEnd = CallEndDetector(start: Date())
        Notifier.remove("ending")
    }

    // MARK: Who is on the call

    /// At the start of a recording: Slack's huddle and the calendar say who is there.
    func gatherParticipants(for id: UUID, startedAt date: Date) {
        if preferences.slackNames, SlackHuddle.trusted {
            let sampler = SlackHuddleSampler()
            // The recording's own clock, which stops while paused, so huddle samples line up with transcript times.
            let clock = SampleClock()
            clock.seconds = recorder.duration
            recordingClockFeed = clock
            sampler.start { clock.paused ? nil : clock.seconds }
            huddles[id] = sampler
        }
        guard preferences.useCalendar, let event = CalendarLookup.current(at: date) else { return }
        update(id) { meeting in
            if meeting.titleEdited == false, !event.title.isEmpty { meeting.title = event.title; meeting.titleEdited = true }
        }
        addParticipants(named: event.attendees, to: id, createUnknown: event.attendees.count <= 8)
    }
    /// After a recording: the people Slack showed join the meeting's participants, and become People if new.
    func finishHuddle(for id: UUID) {
        guard let sampler = huddles[id] else { return }
        sampler.stop()
        let myNames = Set(([me?.name] + (me?.aliases ?? [])).compactMap { $0?.lowercased() })
        addParticipants(named: sampler.participants.filter { !myNames.contains($0.lowercased()) }, to: id, createUnknown: true)
    }
    func addParticipants(named names: [String], to id: UUID, createUnknown: Bool) {
        var found: [UUID] = []
        for name in names {
            let key = name.lowercased()
            if let person = people.first(where: { !$0.isMe && ([$0.name] + $0.aliases).contains { $0.lowercased() == key } }) {
                found.append(person.id)
            } else if createUnknown {
                let person = Person(name: name)
                savePerson(person)
                found.append(person.id)
            }
        }
        guard !found.isEmpty else { return }
        update(id) { meeting in
            var participants = meeting.participants ?? []
            for person in found where !participants.contains(person) { participants.append(person) }
            meeting.participants = participants
        }
    }
    /// Lines Slack attributed to one person while they spoke: names stronger than a voice match.
    func applyHuddleNames(_ lines: [TranscriptSegment], meetingID: UUID) -> [TranscriptSegment] {
        guard let sampler = huddles.removeValue(forKey: meetingID) else { return lines }
        let myNames = ([me?.name] + (me?.aliases ?? [])).compactMap { $0 }
        return lines.map { line in
            guard line.source == "system", let name = sampler.name(for: line.start, end: line.end, excluding: myNames),
                  let person = people.first(where: { ([$0.name] + $0.aliases).contains { $0.caseInsensitiveCompare(name) == .orderedSame } }) else { return line }
            var line = line
            line.person = person.id
            line.name = person.name
            return line
        }
    }

    // MARK: Export folder

    /// Writes a finished meeting to the export folder two seconds after its last change, so typing notes doesn't write
    /// on every key.
    func scheduleExport(_ id: UUID) {
        exportTasks[id]?.cancel()
        exportTasks[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            self.exportTasks[id] = nil
            self.exportToFolder(id)
        }
    }
    func exportAll() {
        for meeting in meetings where meeting.status == .ready && !meeting.segments.isEmpty { exportToFolder(meeting.id) }
    }
    func exportToFolder(_ id: UUID) {
        guard let path = preferences.exportFolder, let index = meetings.firstIndex(where: { $0.id == id }), meetings[index].status == .ready else { return }
        let meeting = meetings[index]
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        do {
            guard let written = try FolderExport.write(meeting, to: folder, previousHash: meeting.exportHash, previousFile: meeting.exportFile) else { return }
            // A renamed meeting gets a new file; the old one goes to the Trash only if nobody edited it.
            if let old = meeting.exportFile, old != written.url.lastPathComponent {
                let previous = folder.appendingPathComponent(old)
                if let data = try? Data(contentsOf: previous), FolderExport.sha256(data) == meeting.exportHash {
                    try? FileManager.default.trashItem(at: previous, resultingItemURL: nil)
                }
            }
            guard meeting.exportHash != written.hash || meeting.exportFile != written.url.lastPathComponent else { return }
            meetings[index].exportHash = written.hash
            meetings[index].exportFile = written.url.lastPathComponent
            try library.save(meetings[index])
        } catch { self.error = error.localizedDescription }
    }

    // MARK: Diagnostics

    /// What helps a bug report, without keys, names, titles or transcripts.
    func diagnostics() -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let log = (try? String(contentsOf: library.root.appendingPathComponent("engine.log"), encoding: .utf8)) ?? ""
        let tail = log.split(whereSeparator: \.isNewline).suffix(20).joined(separator: "\n")
        let lines = [
            "Ultra Transcribe \(info["CFBundleShortVersionString"] as? String ?? "development") (\(info["CFBundleVersion"] as? String ?? "-"))",
            "macOS \(ProcessInfo.processInfo.operatingSystemVersionString), \(ProcessInfo.processInfo.physicalMemory / 1_073_741_824) GB",
            "Mode: \(preferences.mode.title), Superwhisper connected: \(preferences.cloudConnected)",
            "Speech: \(preferences.transcriptionModel.rawValue), local: \(preferences.model.rawValue), installed: \(engine.installed.map(\.rawValue).sorted().joined(separator: ", "))",
            "Notes: \(preferences.analysisProviderName) \(preferences.analysisModel), Ask: \(preferences.askProvider.rawValue)",
            "Languages: \(preferences.languages.joined(separator: ", ")), live: \(preferences.liveTranscription), voices: \(preferences.identifyVoices)",
            "Calls: offer \(preferences.detectCalls), stop \(preferences.stopWhenCallEnds), Slack \(preferences.slackNames) (Accessibility \(SlackHuddle.trusted)), calendar \(preferences.useCalendar)",
            "Meetings: \(meetings.count), people: \(people.count), with voice: \(people.filter(\.hasVoice).count)",
            "", "Engine log (last 20 lines):", tail.isEmpty ? "(empty)" : tail
        ]
        return lines.joined(separator: "\n")
    }

    // MARK: Commands

    /// `ultra start`, `stop` and `toggle` post a distributed notification; only processes of this user can.
    func listenForCommands() {
        guard Notifier.available else { return }
        DistributedNotificationCenter.default().addObserver(forName: Self.commandNotification, object: nil, queue: .main) { [weak self] note in
            let command = note.userInfo?["command"] as? String
            MainActor.assumeIsolated {
                guard let self else { return }
                switch command {
                case "start": self.startRecording()
                case "stop": self.stopRecording()
                case "toggle": if self.activeID != nil { self.stopRecording() } else { self.startRecording() }
                default: break
                }
            }
        }
    }
}

/// The recording's elapsed time, written on the main actor once a second and read by the huddle sampler's queue.
final class SampleClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0.0
    private var isPaused = false
    var seconds: Double {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
    var paused: Bool {
        get { lock.withLock { isPaused } }
        set { lock.withLock { isPaused = newValue } }
    }
}
