import Foundation

extension AppState {
    /// One click: creates an automatically named meeting and starts capturing immediately.
    func startRecording() {
        guard canStart else { return }
        starting = true
        startupTask = Task { await start(); startupTask = nil }
    }
    private func start() async {
        defer { starting = false; pendingID = nil }
        guard activeID == nil, !preparingToQuit else { return }
        error = nil
        var meeting = Meeting(title: Meeting.automaticTitle())
        meeting.titleEdited = false
        meeting.model = preferences.transcriptionModel
        meeting.source = preferences.source
        if !nextParticipants.isEmpty { meeting.participants = nextParticipants }
        if nextGuests > 0 { meeting.guests = nextGuests }
        meeting.status = .processing
        meeting.captureError = "Recording setup did not finish."
        pendingID = meeting.id
        let recordingID = meeting.id
        recorder.onError = { [weak self] message in self?.captureFailed(message, for: recordingID) }
        do {
            try library.save(meeting)
            meetings.insert(meeting, at: 0)
            selectedID = meeting.id
            let (recording, warning) = try await recorder.start(folder: library.folder(meeting.id), source: meeting.source, microphone: preferences.microphone, channel: preferences.microphoneChannel)
            if let warning { self.error = warning }
            if recording != meeting.source { update(meeting.id) { $0.source = recording } }
            try Task.checkCancellation()
            activeID = meeting.id
            update(meeting.id) { $0.status = .recording; $0.captureError = nil }
            clock.seconds = 0
            recordingTimer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, !self.recorder.paused, self.activeID != nil else { return }
                    self.clock.seconds = self.recorder.duration
                }
            }
            if let recordingTimer { RunLoop.main.add(recordingTimer, forMode: .common) }
            beginCallTracking(startedAt: Date())
            gatherParticipants(for: meeting.id, startedAt: Date())
            yieldMaintenance(for: meeting.id)
            beginLiveTranscription(meeting.id)
        } catch is CancellationError {
            await recorder.stop()
            update(meeting.id) { $0.status = .failed; $0.captureError = "Recording setup did not finish."; $0.error = "Recording setup was cancelled." }
        } catch {
            await recorder.stop()
            update(meeting.id) { $0.status = .failed; $0.captureError = "Recording setup did not finish."; $0.error = error.localizedDescription }
            self.error = error.localizedDescription
        }
    }
    func togglePause() {
        guard activeID != nil, !stopping else { return }
        recorder.togglePause()
    }
    /// Finalizes the audio, queues transcription and shows the meeting, unless it stopped on its own when a call ended.
    func stopRecording(showAfter: Bool = true) {
        guard activeID != nil, !stopping else { return }
        Task { await stop(showAfter: showAfter) }
    }
    func stop(processAfter: Bool = true, showAfter: Bool = true) async {
        guard let id = activeID, !stopping else { return }
        stopping = true
        defer { stopping = false }
        recordingTimer?.invalidate()
        recordingTimer = nil
        endCallTracking()
        clock.seconds = recorder.duration
        await recorder.stop()
        update(id) {
            $0.duration = clock.seconds
            $0.captureError = $0.captureError ?? recorder.captureFailure
            $0.status = $0.captureError == nil ? .interrupted : .failed
            if let failure = $0.captureError { $0.error = "Recording is incomplete: \(failure). Retained audio is protected from automatic deletion." }
        }
        activeID = nil
        nextParticipants = []
        nextGuests = 0
        finishHuddle(for: id)
        let live = liveID == id
        guard processAfter && !preparingToQuit else {
            if live { engine.cancel() }
            return
        }
        selectedID = id
        if live {
            // The live transcription already has everything but the last moments; closing the files lets it finish.
            processingID = id
            update(id) { $0.status = .processing; $0.error = nil }
            do { try engine.finish(folder: library.folder(id)) }
            catch {
                engine.cancel()
                self.error = "The transcript couldn’t be finished: \(error.localizedDescription) The audio is saved; choose Transcribe Again."
            }
        } else {
            transcribe(id)
        }
        if showAfter { showMeeting(id) }
    }
    func captureFailed(_ message: String, for recordingID: UUID? = nil) {
        guard let id = recordingID ?? activeID else { error = message; return }
        update(id) { $0.captureError = message; $0.status = .failed; $0.error = "Recording is incomplete: \(message). Retained audio is protected from automatic deletion." }
        error = "Recording stopped: \(message). Audio captured so far remains on this Mac."
        if id == activeID && !stopping { Task { await stop(processAfter: false) } }
    }
    func cancelProcessing() {
        queued.removeAll()
        startupTask?.cancel()
        operationTask?.cancel()
        engine.cancel()
    }
    func prepareToQuit() async {
        preparingToQuit = true
        cancelProcessing()
        analysisTask?.cancel()
        if let startupTask { await startupTask.value }
        if let operationTask { await operationTask.value }
        await stop(processAfter: false)
    }
    func runOperation(_ work: @escaping @MainActor () async -> Void) {
        guard operationTask == nil, !preparingToQuit else { return }
        operationTask = Task {
            defer {
                operationTask = nil
                // Also after a cancel: meetings queued while it unwound would otherwise wait for the next event. A Versus
                // comparison only runs when nothing else is waiting.
                if !queued.isEmpty && !preparingToQuit { drainQueue() } else { continueVersus() }
            }
            guard !Task.isCancelled else { return }
            await work()
        }
    }
}
