import AppKit
import Foundation

/// What a correction can teach: names or terms for the custom vocabulary, and the misheard word it replaced.
struct TermSuggestion: Equatable { let meetingID: UUID; let terms: [String]; var fix: SpellingFix? }

extension AppState {
    func install(_ model: ASRModel) async {
        do { try await engine.setup(model: model) }
        catch is CancellationError { }
        catch { self.error = error.localizedDescription }
        drainQueue() // meetings stopped during the download were queued and are transcribed now
    }
    func deleteModel(_ model: ASRModel) {
        do { try engine.delete(model) }
        catch { self.error = error.localizedDescription }
    }
    /// Superwhisper mode transcribes with Scribe. Local mode never uploads: it keeps the local model a meeting was
    /// transcribed with while it is installed, so redoing it stays consistent, and otherwise uses the chosen one.
    func speechModel(for meeting: Meeting) -> ASRModel {
        if preferences.mode == .superwhisper { return .scribe }
        return !meeting.model.isCloud && engine.ready(meeting.model) ? meeting.model : preferences.model
    }
    /// A downloaded local model for redoing one line, whatever transcribed the meeting.
    func lineModel(for meeting: Meeting) -> ASRModel? {
        [meeting.model, preferences.model].first { !$0.isCloud && engine.ready($0) }
    }
    /// The local model that steps in when Scribe can't transcribe, if the user allows it and it is downloaded.
    var fallbackModel: ASRModel? {
        preferences.mode == .superwhisper && preferences.fallbackToLocal && engine.ready(preferences.model) ? preferences.model : nil
    }
    /// Queues local transcription. Recording a new meeting never waits for this.
    func transcribe(_ id: UUID) {
        guard !queued.contains(id), processingID != id, identifyingID != id else { return }
        queued.append(id)
        yieldVersus() // the stopped comparison's operation drains the queue as it ends
        drainQueue()
    }
    func drainQueue() {
        runOperation { [weak self] in
            // A download or setup in progress owns the engine; queued meetings wait for it instead of being dropped.
            while let self, !Task.isCancelled, !self.queued.isEmpty, !self.engine.busy {
                await self.process(self.queued.removeFirst())
            }
        }
    }
    /// Stores a transcribed meeting's audio as lossless FLAC. It runs inside an operation, so the worker never reads
    /// a folder while its files are being swapped.
    func compactAudio(_ id: UUID) async {
        guard let meeting = meetings.first(where: { $0.id == id }), meeting.status == .ready, !meeting.audioDeleted, activeID != id else { return }
        let folder = library.folder(id)
        compactingID = id // retention, Delete Audio and Trash wait while its files are swapped
        defer { compactingID = nil }
        let work = Task.detached(priority: .utility) { try AudioArchive.compact(folder: folder) }
        do { _ = try await withTaskCancellationHandler(operation: { try await work.value }, onCancel: { work.cancel() }) }
        catch is CancellationError { return }
        catch { self.error = "This meeting's audio couldn't be compressed: \(error.localizedDescription)" }
    }
    /// Compresses earlier meetings' audio, one meeting per operation, when nothing else is running. A recording
    /// that starts meanwhile cancels it (`yieldMaintenance`), so live transcription isn't held up.
    func compactLibrary() {
        guard activeID == nil, !preparingToQuit, operationTask == nil, !engine.busy,
              let id = meetings.first(where: { $0.status == .ready && !$0.audioDeleted && library.hasUncompressedAudio($0.id) })?.id else { return }
        runOperation { [weak self] in
            await self?.compactAudio(id)
            guard let self, !Task.isCancelled else { return }
            Task { @MainActor [weak self] in self?.compactLibrary() } // runs after this operation has released the slot
        }
    }
    /// Stops background compression or a Versus comparison for a recording, then starts live transcription once the
    /// slot is free. The comparison's model goes back to the front of the line and runs again after the meeting.
    func yieldMaintenance(for id: UUID) {
        guard compactingID != nil || versus?.current != nil, let operationTask else { return }
        yieldVersus()
        operationTask.cancel()
        Task { @MainActor [weak self] in
            await operationTask.value
            guard let self, self.activeID == id else { return }
            self.beginLiveTranscription(id)
        }
    }
    /// Transcribes while the meeting records, so Stop only has the last sentence left. Skipped when the engine is
    /// busy with another meeting or the model isn't installed; the meeting is then transcribed after Stop as usual.
    func beginLiveTranscription(_ id: UUID) {
        guard preferences.liveTranscription, !preferences.transcriptionModel.isCloud, operationTask == nil, !engine.busy, engine.ready(preferences.transcriptionModel) else { return }
        runOperation { [weak self] in await self?.process(id, live: true) }
    }
    func process(_ id: UUID, live requested: Bool = false) async {
        // A recording stopped before its live task started is finished files: transcribe it normally, once.
        let live = requested && activeID == id
        guard processingID == nil, liveID == nil, !engine.busy, let meeting = meetings.first(where: { $0.id == id }) else { return }
        if requested && !live && queued.contains(id) { return }
        var configuration = preferences
        configuration.model = speechModel(for: meeting)
        var notice: String?
        if configuration.model.isCloud && !engine.ready(.scribe), let local = fallbackModel {
            configuration.model = local
            notice = "Transcribed on this Mac with \(local.fullName) because Superwhisper isn’t connected."
        }
        guard engine.ready(configuration.model) else {
            let next = configuration.model.isCloud ? "Connect Superwhisper in Settings → Mode" : "Download the speech model in Settings → Transcription"
            if !live { update(id) { $0.status = .interrupted; $0.error = "Your recording is saved. \(next), then choose Transcribe Again." } }
            return
        }
        if live { liveID = id } else { processingID = id }
        defer { liveID = nil; processingID = nil }
        do {
            try Task.checkCancellation()
            update(id) {
                if !live { $0.status = .processing; $0.error = nil }
                $0.model = configuration.model
            }
            var segments: [TranscriptSegment]
            do {
                segments = try await engine.transcribe(folder: library.folder(id), preferences: configuration, live: live)
            } catch where configuration.model.isCloud && !(error is CancellationError) && !Task.isCancelled && fallbackModel != nil {
                guard let local = fallbackModel else { throw error }
                notice = "Transcribed on this Mac with \(local.fullName) because Superwhisper failed: \(error.localizedDescription)"
                configuration.model = local
                update(id) { $0.model = local }
                segments = try await engine.transcribe(folder: library.folder(id), preferences: configuration)
            }
            try Task.checkCancellation()
            segments = await finish(segments, meetingID: id, configuration: configuration)
            try Task.checkCancellation()
            update(id) {
                $0.notice = notice
                $0.replaceTranscript(segments)
                $0.status = $0.captureError == nil ? .ready : .failed
                $0.error = $0.captureError.map { "This recording is incomplete: \($0). Its audio is protected from automatic deletion." }
                    ?? (segments.isEmpty ? "No speech was detected. Check your microphone and Mac audio permissions in Settings → Recording." : nil)
            }
            notifyReady(id)
            if preferences.analyzeAfterTranscription && !segments.isEmpty { analyze(id) }
            await compactAudio(id)
        } catch {
            // A live transcription that ends before Stop (or with a recording that won't be transcribed) leaves the
            // meeting alone; Stop then transcribes it as usual.
            guard processingID == id else { return }
            if live && !(error is CancellationError) && !preparingToQuit {
                queued.append(id)
                return
            }
            update(id) {
                if $0.status == .processing { $0 = library.recover($0) }
                $0.status = .failed
                $0.error = error is CancellationError ? "Transcription cancelled. The audio is safe; choose Transcribe Again when ready." : error.localizedDescription
            }
        }
    }
    func notifyReady(_ id: UUID, title: String = "Transcript ready", body: String = "Your meeting is transcribed. Click to open it.") {
        guard preferences.notifyWhenReady, Notifier.available, NSApp?.isActive == false, let meeting = meetings.first(where: { $0.id == id }), !meeting.keptSegments.isEmpty else { return }
        // The meeting's title stays out of the notification: it can show on the lock screen and may name something confidential.
        Notifier.post(id: id.uuidString, title: title, body: body, info: ["meeting": id.uuidString])
    }
    /// Transcribes one line again, as the given language or detecting it.
    func retranscribe(_ id: UUID, line: TranscriptSegment, as language: String?) {
        guard redoingLineID == nil, let meeting = meetings.first(where: { $0.id == id }), !meeting.audioDeleted else { return }
        guard operationTask == nil, !engine.busy else {
            error = "Wait for the current transcription to finish, then transcribe the line again."
            return
        }
        var configuration = preferences
        guard let model = lineModel(for: meeting) else {
            error = "Transcribing one line again needs a local speech model. Download one in Settings → Transcription, or edit the line instead."
            return
        }
        configuration.model = model
        redoingLineID = line.id
        runOperation { [weak self] in
            guard let self else { return }
            defer { self.redoingLineID = nil }
            do {
                let result = try await self.engine.transcribe(line: line, folder: self.library.folder(id), preferences: configuration, language: language)
                self.update(id) { meeting in
                    guard let index = meeting.segments.firstIndex(where: { $0.id == line.id }) else { return }
                    var segments = meeting.segments
                    segments[index].text = result.text.isEmpty ? segments[index].text : Corrections.apply(result.text, fixes: self.preferences.replacements, terms: self.knownSpellings)
                    segments[index].language = result.language ?? language
                    segments[index].confidence = result.confidence
                    meeting.replaceTranscript(segments)
                }
            } catch is CancellationError {
            } catch {
                self.error = "This line could not be transcribed again: \(error.localizedDescription)"
            }
        }
    }
    /// Saves a corrected line and offers new names or terms for the custom vocabulary.
    func editLine(_ id: UUID, line: UUID, text: String) {
        let corrected = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let meeting = meetings.first(where: { $0.id == id }), let index = meeting.segments.firstIndex(where: { $0.id == line }), !corrected.isEmpty, corrected != meeting.segments[index].text else { return }
        let terms = Self.newTerms(in: corrected, replacing: meeting.segments[index].text, known: preferences.vocabulary)
        let fix = Corrections.swappedWord(from: meeting.segments[index].text, to: corrected)
            .flatMap { fix in preferences.replacements.contains { $0.heard.lowercased() == fix.heard.lowercased() } ? nil : fix }
        update(id) {
            var segments = $0.segments
            segments[index].text = corrected
            segments[index].confidence = 1
            $0.replaceTranscript(segments)
        }
        termSuggestion = terms.isEmpty && fix == nil ? nil : TermSuggestion(meetingID: id, terms: terms, fix: fix)
    }
    /// Keeps only part of a finished meeting (see `Meeting.trim`). Not while it records, transcribes or is analyzed,
    /// so notes in progress always match the part they were made from.
    func trim(_ id: UUID, from: Double?, until: Double?) {
        guard !isProtected(id), analyzingID != id else { return }
        update(id) { $0.trim(from: from, until: until) }
    }
    /// Capitalized words or words with digits that a correction added: likely names, products or jargon.
    nonisolated static func newTerms(in corrected: String, replacing original: String, known vocabulary: String) -> [String] {
        let old = Set(original.lowercased().components(separatedBy: .alphanumerics.inverted))
        let known = Set(vocabulary.lowercased().components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        var terms: [String] = []
        for word in corrected.components(separatedBy: .whitespacesAndNewlines).map({ $0.trimmingCharacters(in: .punctuationCharacters) }) where word.count >= 2 {
            let lower = word.lowercased()
            guard !old.contains(lower), !known.contains(lower), !terms.contains(word), word.first?.isUppercase == true || word.contains(where: \.isNumber) else { continue }
            terms.append(word)
        }
        return Array(terms.prefix(4))
    }
    func addTerms(_ terms: [String]) {
        let known = Set(preferences.terms.map { $0.lowercased() })
        let added = terms.filter { !known.contains($0.lowercased()) }
        if !added.isEmpty {
            let existing = preferences.vocabulary.trimmingCharacters(in: .whitespacesAndNewlines)
            preferences.vocabulary = ([existing].filter { !$0.isEmpty } + added).joined(separator: ", ")
        }
        savePreferences()
        termSuggestion = nil
    }
    /// Applies spellings to a meeting's transcript; `remember` keeps them for every new transcript too.
    func applyFixes(_ fixes: [SpellingFix], to id: UUID, remember: Bool) {
        if remember {
            for fix in fixes {
                preferences.replacements.removeAll { $0.heard.lowercased() == fix.heard.lowercased() }
                preferences.replacements.append(fix)
            }
            addTerms(fixes.map(\.write).filter { !$0.contains(" ") })
        }
        update(id) { meeting in
            meeting.replaceTranscript(Corrections.apply(meeting.segments, fixes: fixes, terms: []))
            meeting.fixSuggestions = meeting.fixSuggestions?.filter { suggestion in !fixes.contains { $0.heard == suggestion.heard } }
            if meeting.fixSuggestions?.isEmpty == true { meeting.fixSuggestions = nil }
        }
        termSuggestion = nil
    }
    func analyze(_ id: UUID) {
        guard analyzingID == nil, let meeting = meetings.first(where: { $0.id == id }), !meeting.keptSegments.isEmpty else { return }
        analysisFailure = nil
        let template = preferences.template
        let model = preferences.analysisModel
        let context = analysisContext(for: meeting)
        let spellings = context.terms + people.flatMap { [$0.name] + $0.aliases }
        let suggest = preferences.suggestFixes && !spellings.isEmpty
        let system = OpenRouter.instructions(template, suggestFixes: suggest)
        let input = meeting.analysisInput(context)
        let run: () async throws -> MeetingAnalysis
        switch preferences.analysisProvider {
        case .openRouter:
            let key = readKey()
            guard !key.isEmpty else {
                analysisFailure = AnalysisFailure(id: id, message: "Add your OpenRouter API key in Settings → AI Analysis to analyze meetings.")
                return
            }
            run = { try await OpenRouter.analyze(meeting: meeting, system: system, input: input, model: model, key: key) }
        case .superwhisper:
            guard let credentials = readCloud() else {
                analysisFailure = AnalysisFailure(id: id, message: "Connect Superwhisper in Settings → Mode to analyze meetings with its models.")
                return
            }
            run = { try await Superwhisper.analyze(meeting: meeting, system: system, input: input, model: model, credentials: credentials) }
        }
        analyzingID = id
        analysisTask = Task {
            defer { analyzingID = nil; analysisTask = nil }
            do {
                let result = try await run()
                try Task.checkCancellation()
                let previous = meetings.first { $0.id == id }?.title
                let fixes = suggest ? Self.usableFixes(result.fixes, spellings: spellings, transcript: meeting.transcript) : []
                update(id) {
                    $0.apply(result, template: template.name, model: model)
                    $0.fixSuggestions = fixes.isEmpty ? nil : fixes
                }
                if meetings.first(where: { $0.id == id })?.title != previous { flashRename(id) }
            } catch is CancellationError {
            } catch {
                analysisFailure = AnalysisFailure(id: id, message: error.localizedDescription)
            }
        }
    }
    func cancelAnalysis() { analysisTask?.cancel() }
    func analysisContext(for meeting: Meeting) -> AnalysisContext {
        AnalysisContext(me: me, participants: (meeting.participants ?? []).compactMap { person($0) }, guests: meeting.guests, people: people, terms: preferences.terms)
    }
    /// Keeps only suggestions the model was allowed to make: a misspelling that is in the transcript, corrected to a
    /// spelling the user gave, never something already spelled right.
    nonisolated static func usableFixes(_ fixes: [SpellingFix], spellings: [String], transcript: String) -> [SpellingFix] {
        let allowed = Set(spellings.map { $0.lowercased() })
        let text = transcript.lowercased()
        var seen = Set<String>()
        return fixes.filter { fix in
            allowed.contains(fix.write.lowercased()) && !allowed.contains(fix.heard.lowercased())
                && Corrections.replacingWord(fix.heard, with: "\u{0}", in: text) != text && seen.insert(fix.heard.lowercased()).inserted
        }
    }
    /// Briefly highlights a meeting the AI just renamed, so the new name is noticed in the sidebar.
    func flashRename(_ id: UUID) {
        renamedID = id
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            if renamedID == id { renamedID = nil }
        }
    }
}
