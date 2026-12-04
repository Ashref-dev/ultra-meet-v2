import AppKit
import SwiftUI

struct MeetingDetail: View {
    @ObservedObject var state: AppState
    let meeting: Meeting
    @State private var tab = "Transcript"
    @State private var deleteAudioConfirmation = false
    @StateObject private var playback = AudioPlayback()
    @State private var copied = false
    @State private var playingLineID: UUID?
    @State private var followsNewest = true
    /// Listed from the meeting folder when it changes, not on every render; `nil` until the first listing.
    @State private var listedAudio: [URL]?
    /// Versus mode runs, read from the meeting folder when it changes or a run is saved.
    @State private var versusRuns: [VersusRun] = []
    @State private var versusHidden: Set<String>?
    /// A new person being created to name a colleague's lines.
    @State private var naming: Naming?
    struct Naming: Identifiable { let id = UUID(); let lines: Set<UUID>; let person: Person }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.offscreen) private var offscreen
    var isActive: Bool { meeting.id == state.activeID }
    var isLive: Bool { meeting.id == state.liveID }
    var isTranscribing: Bool { meeting.id == state.processingID || meeting.id == state.pendingID || state.queued.contains(meeting.id) }
    var isAnalyzing: Bool { meeting.id == state.analyzingID }
    static let tabs = [TabItem(id: "Transcript", symbol: "waveform"), TabItem(id: "AI notes", symbol: "sparkles"), TabItem(id: "My notes", symbol: "pencil"),
                       TabItem(id: "Versus", symbol: "rectangle.split.3x1", experimental: true)]
    var body: some View {
        VStack(spacing: 0) {
            header
            TabStrip(tabs: Self.tabs, selection: $tab).padding(.horizontal, 12).padding(.bottom, 8)
            Divider()
            if let error = meeting.error, !isActive { notice(error) }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .id(tab)
                .transition(reduceMotion ? .identity : .opacity.animation(Theme.feedback))
            if playback.duration > 0 { PlayerBar(playback: playback, clock: playback.clock) }
            if isActive {
                VStack(spacing: 0) {
                    Divider()
                    DotWaveform(meter: state.recorder.levels, live: true, paused: state.recorder.paused)
                        .frame(height: 48)
                        .padding(.horizontal, 24)
                        .padding(.top, 12)
                    RecorderControls(state: state)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                }
            }
        }
        .background(Theme.paper)
        .onChange(of: AudioFolder(id: meeting.id, deleted: meeting.audioDeleted, status: meeting.status, offscreen: offscreen), initial: true) { _, folder in
            if !folder.offscreen { listedAudio = listAudio(); consumeSeek() }
        }
        .onChange(of: state.pendingSeek?.seconds) { _, _ in consumeSeek() }
        .onChange(of: meeting.id) { _, _ in playback.stop(); copied = false; followsNewest = true; tab = "Transcript"; versusHidden = nil }
        .task(id: VersusSource(id: meeting.id, revision: state.versusRevision)) {
            let library = state.library, id = meeting.id
            versusRuns = await Task.detached(priority: .userInitiated) { library.loadVersus(id) }.value
        }
        .onChange(of: tab) { _, _ in copied = false }
        .onChange(of: state.activeID) { _, id in if id != nil { playback.stop() } }
        .onChange(of: meeting.audioDeleted) { _, deleted in if deleted { playback.stop() } }
        .onChange(of: meeting.keptRange) { _, _ in playback.limit(from: playRange.from, until: playRange.until) }
        .onDisappear { playback.stop() }
        .background(KeyMonitor { key in
            // Space plays or pauses a finished meeting's audio; it never starts or stops a recording.
            guard key == KeyMonitor.space, canSeek, !isLive, !isTranscribing else { return false }
            if playback.duration > 0 { playback.togglePause() } else { play(audioFiles) }
            return true
        })
        .onReceive(playback.clock.$position) { position in
            let line = playback.duration > 0 ? playingLine(at: position) : nil
            if line != playingLineID { playingLineID = line }
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.6))
            copied = false
        }
        .sheet(item: $naming) { naming in
            PersonEditor(state: state, person: naming.person) { saved in state.label(naming.lines, in: meeting.id, as: saved.id) }
        }
        .confirmationDialog("Delete this meeting’s audio?", isPresented: $deleteAudioConfirmation) {
            Button("Delete Audio", role: .destructive) { playback.stop(); state.deleteAudio(meeting.id) }
        } message: { Text("The transcript and notes stay. The audio moves to the Trash, and the meeting can’t be played or transcribed again.") }
    }

    // MARK: Header

    var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                StatusBadge(meeting: meeting)
                Spacer()
                GlassControls {
                    HStack(spacing: 8) {
                        Button { copyContent() } label: {
                            HStack(spacing: 6) {
                                Label(copied ? "Copied" : "Copy \(copyNoun)", systemImage: copied ? "checkmark" : "doc.on.doc")
                                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                                ShortcutHint("⌘⇧C")
                            }
                        }
                        .buttonStyle(ControlStyle(compact: true)).animation(reduceMotion ? nil : Theme.feedback, value: copied)
                        .keyboardShortcut("c", modifiers: [.command, .shift])
                        .disabled(nothingToCopy)
                        .help(nothingToCopy ? "Nothing to copy yet" : "Copy the \(copyNoun) (⌘⇧C)")
                        Menu {
                            Button("Markdown…") { state.export(meeting) }
                            Button("Markdown for Obsidian…") { state.export(meeting, frontmatter: true) }
                            Button("Word Document…") { state.export(meeting, format: .word) }
                            Button("Subtitles (SRT)…") { state.export(meeting, format: .subtitles) }.disabled(meeting.keptSegments.isEmpty)
                            Button("Plain Text…") { state.export(meeting, format: .text) }
                        } label: {
                            HStack(spacing: 6) { Label("Export", systemImage: "square.and.arrow.up"); ShortcutHint("⌘⇧E") }
                        } primaryAction: { state.export(meeting) }
                        .menuStyle(.button).buttonStyle(ControlStyle(compact: true)).fixedSize()
                        .help("Export as Markdown (⌘⇧E), or choose Word, subtitles or plain text")
                        .background { Button("Export") { state.export(meeting) }.keyboardShortcut("e", modifiers: [.command, .shift]).opacity(0).allowsHitTesting(false).accessibilityHidden(true) }
                        actions
                    }
                }
            }
            EditableTitle(title: meeting.title, size: 26) { state.rename(meeting.id, to: $0) }
                .padding(.top, 8)
            HStack(spacing: 12) {
                Group {
                    if isActive {
                        ElapsedReader(clock: state.clock) { MonoLabel(metadata(duration: $0)) }
                    } else {
                        MonoLabel(metadata(duration: meeting.keptDuration))
                    }
                }
                .help(meeting.segments.isEmpty || isActive ? "" : "Transcribed with \(meeting.model.fullName)")
                Spacer()
                if !meeting.keptSegments.isEmpty && !isActive {
                    MeetingPeopleStrip(state: state, meeting: meeting)
                }
            }
        }
        .padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 16)
    }
    func metadata(duration: Double) -> String {
        ([meeting.createdAt.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year().hour().minute()), Meeting.timestamp(duration)]
            + (meeting.segments.isEmpty || isActive ? [] : [meeting.model.fullName])).joined(separator: " · ")
    }
    var actions: some View {
        MoreMenu(label: "More actions") {
            Button("Analyze with AI") { tab = "AI notes"; state.analyze(meeting.id) }.disabled(meeting.keptSegments.isEmpty || state.analyzingID != nil)
            Button("Transcribe Again") { state.transcribe(meeting.id) }.disabled(!canSeek || isTranscribing || isLive)
            Button("Identify Voices Again") { state.identifyVoicesAgain(meeting.id) }
                .disabled(meeting.audioDeleted || state.isProtected(meeting.id) || !meeting.segments.contains { $0.source == "system" })
            Button("Compare Speech Models…") { tab = "Versus" }
            Divider()
            FolderMenu(state: state, meeting: meeting)
            Divider()
            Group {
                Button("Play Meeting") { play(audioFiles) }
                if audioFiles.count > 1 {
                    ForEach(audioFiles, id: \.self) { url in Button("Play \(label(for: url)) Only") { play([url]) } }
                }
            }
            .disabled(isActive || audioFiles.isEmpty)
            Button("Show in Finder") { NSWorkspace.shared.open(state.library.folder(meeting.id)) }
            Divider()
            Button("Delete Audio…", role: .destructive) { deleteAudioConfirmation = true }.disabled(isActive || isTranscribing || meeting.audioDeleted)
        }
    }
    /// The meeting's error with its next steps. As with AI notes failures, a message that names a Settings pane opens
    /// it. Without the speech model, Transcribe Again would only repeat the error, so only Settings is offered.
    func notice(_ message: String) -> some View {
        let canRetry = canSeek && !isTranscribing && meeting.segments.isEmpty
        let model = state.speechModel(for: meeting)
        let modelMissing = canRetry && !state.engine.ready(model)
        let pane: SettingsPane? = modelMissing ? (model.isCloud ? .mode : .transcription) : SettingsPane.mentioned(in: message)
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(Theme.orange)
            Text(message).font(.system(size: 12)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer()
            GlassControls {
                HStack(spacing: 8) {
                    if let pane { Button("Open Settings") { state.showSettings(pane) }.buttonStyle(ControlStyle(compact: true)) }
                    if canRetry && !modelMissing { Button("Transcribe Again") { state.transcribe(meeting.id) }.buttonStyle(ControlStyle(compact: true)) }
                }
            }
        }
        .padding(.horizontal, 24).padding(.vertical, 12).background(Theme.orange.opacity(0.07))
    }

    // MARK: Content

    @ViewBuilder var content: some View {
        switch tab {
        case "My notes":
            NoteEditor(text: Binding(get: { meeting.notes }, set: { value in state.update(meeting.id) { $0.notes = value } }), placeholder: "Anything worth remembering…", fontSize: 14, inset: CGSize(width: 19, height: 24), fade: 24, framed: false)
        case "AI notes":
            AnalysisView(state: state, meeting: meeting, seek: canSeek ? { play(audioFiles, at: $0) } : nil)
        case "Versus":
            VersusView(state: state, meeting: meeting, runs: versusRuns, blocker: versusBlocker, hidden: $versusHidden,
                       clock: playback.clock, playing: playback.playing, seek: canSeek ? { play(audioFiles, at: $0) } : nil)
        default:
            transcript
        }
    }
    /// Lines as the worker finishes them: during a live recording, and while a transcription runs.
    var inProgress: [TranscriptSegment] {
        isLive || meeting.id == state.processingID ? state.engine.partial : []
    }
    @ViewBuilder var transcript: some View {
        if !meeting.segments.isEmpty {
            saved
        } else if !inProgress.isEmpty {
            progressing
        } else {
            placeholder
        }
    }
    var saved: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 8) {
                        PlayheadMap(segments: meeting.segments, duration: meeting.duration, clock: playback.clock, showsPlayhead: playback.duration > 0, seek: canSeek ? { play(audioFiles, at: $0) } : nil,
                                    kept: meeting.isTrimmed ? meeting.keptRange : nil, trim: trimAction)
                        TalkTimeLabels(meeting: meeting)
                        if meeting.isTrimmed {
                            HStack(spacing: 6) {
                                Image(systemName: "scissors").font(.system(size: 10.5, weight: .medium))
                                Text("Kept \(Meeting.timestamp(meeting.keptRange.lowerBound)) to \(Meeting.timestamp(meeting.keptRange.upperBound))")
                                if canTrim {
                                    Button("Restore") { state.trim(meeting.id, from: nil, until: nil) }.buttonStyle(TextLinkStyle())
                                }
                            }
                            .font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
                            .help("Only this part is shown, played, analyzed, exported and copied. Nothing is deleted.")
                        }
                    }
                    .frame(maxWidth: Theme.readingWidth + 84, alignment: .leading)
                    if let audioNotice, !isActive {
                        HStack(spacing: 6) {
                            Image(systemName: "speaker.slash").font(.system(size: 10.5, weight: .medium))
                            Text(meeting.audioDeleted ? "Audio deleted. The transcript and notes are kept." : "Audio files are missing from this meeting’s folder.")
                            if !meeting.audioDeleted {
                                Button("Show in Finder") { NSWorkspace.shared.open(state.library.folder(meeting.id)) }.buttonStyle(TextLinkStyle())
                            }
                        }
                        .font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
                        .help(audioNotice)
                    }
                    if let notice = meeting.notice, !isActive {
                        HStack(spacing: 6) {
                            Image(systemName: "laptopcomputer").font(.system(size: 10.5, weight: .medium))
                            Text(notice)
                        }
                        .font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
                        .frame(maxWidth: Theme.readingWidth + 84, alignment: .leading)
                    }
                    banners.frame(maxWidth: Theme.readingWidth + 84)
                    let showLanguage = meeting.languages.count > 1
                    ForEach(SpeakerBlock.group(meeting.keptSegments)) { block in
                        SpeakerBlockView(block: block, playingID: playingLineID, redoingID: state.redoingLineID, showLanguage: showLanguage, actions: lineActions)
                    }
                }
                .padding(.horizontal, 24).padding(.vertical, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(reduceMotion ? nil : Theme.feedback, value: state.termSuggestion)
                .animation(reduceMotion ? nil : Theme.feedback, value: meeting.voiceHints)
                .animation(reduceMotion ? nil : Theme.feedback, value: meeting.fixSuggestions)
                .thinScrollbars()
            }
            .onChange(of: playingLineID) { previous, line in
                guard let line, playback.playing else { return }
                // The lazy stack knows every speaker turn's id but builds a turn's lines only near the screen, so a
                // line in another turn is reached through its turn; within the turn on screen, the line itself.
                let turn = SpeakerBlock.group(meeting.keptSegments).first { $0.segments.contains { $0.id == line } }
                let target = turn?.segments.contains { $0.id == previous } == true ? line : turn?.id ?? line
                withAnimation(reduceMotion ? nil : Theme.selection) { proxy.scrollTo(target, anchor: .center) }
            }
        }
    }
    var progressing: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    HStack(spacing: 10) {
                        if isLive {
                            Circle().fill(Theme.orange).frame(width: 6, height: 6)
                            MonoLabel("Live transcript · lines appear as people finish sentences", color: Theme.orangeText)
                        } else {
                            DotProgress(value: state.engine.fraction, dots: 24).frame(width: 120, height: 5)
                            MonoLabel(state.engine.message)
                            Spacer()
                            Button("Cancel") { state.cancelProcessing() }.buttonStyle(ControlStyle(kind: .quiet, compact: true))
                        }
                    }
                    ForEach(SpeakerBlock.group(inProgress)) { SpeakerBlockView(block: $0, showLanguage: Set(inProgress.compactMap(\.language)).count > 1) }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 24).padding(.vertical, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
                .thinScrollbars()
            }
            .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { old, new in
                // New lines grow the content without moving it, so only the reader's own scrolling decides whether
                // the newest line is followed.
                guard new.contentOffset != old.contentOffset else { return }
                followsNewest = new.visibleRect.maxY >= new.contentSize.height - 48
            }
            .onChange(of: inProgress.count) { _, _ in
                guard followsNewest else { return }
                withAnimation(reduceMotion ? nil : Theme.selection) { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
    }
    var placeholder: some View {
        VStack(spacing: 12) {
            if isTranscribing {
                DotProgress(value: meeting.id == state.processingID ? state.engine.fraction : nil).frame(width: 240, height: 7)
                Text(meeting.id == state.processingID ? state.engine.message : "Waiting for the previous meeting to finish…").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                Button("Cancel") { state.cancelProcessing() }.buttonStyle(ControlStyle(kind: .quiet, compact: true))
            } else if isActive {
                Text("Listening.").font(.system(size: 18, weight: .medium))
                Text(isLive ? "Lines appear here as people finish sentences." : "Your transcript appears when you stop.").font(.system(size: 13)).foregroundStyle(Theme.secondary)
            } else {
                Text(meeting.status == .ready ? "No speech was detected." : "No transcript yet.").font(.system(size: 18, weight: .medium))
                if let audioNotice {
                    Label { Text(audioNotice) } icon: { Image(systemName: "speaker.slash").foregroundStyle(Theme.orange) }
                        .font(.system(size: 12.5)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
                } else {
                    Button("Transcribe") { state.transcribe(meeting.id) }.buttonStyle(ControlStyle()).padding(.top, 4)
                }
            }
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    var canSeek: Bool { !meeting.audioDeleted && !isActive && !audioFiles.isEmpty }
    /// Why other models can't transcribe this meeting for Versus mode right now.
    var versusBlocker: String? {
        if isActive || isLive { return "Versus mode compares models on a finished meeting. It’s available after you stop recording." }
        if isTranscribing { return "Available when this meeting’s transcription finishes." }
        if meeting.audioDeleted { return "This meeting’s audio was deleted, so other models can’t transcribe it. Earlier comparisons stay readable." }
        if audioFiles.isEmpty { return listedAudio == nil ? "Looking for this meeting’s audio…" : "This meeting’s audio files are missing from its folder, so other models can’t transcribe it." }
        if let job = state.versus, job.isRunning, job.meetingID != meeting.id {
            return "Versus mode is comparing models on another meeting. This one can be compared when that finishes."
        }
        return nil
    }
    struct VersusSource: Equatable { let id: UUID; let revision: Int }
    /// Finished meetings only, with or without audio: the trim is a window on the transcript.
    var canTrim: Bool { !isActive && !isLive && !isTranscribing && !isAnalyzing }
    var trimAction: ((Double?, Double?) -> Void)? {
        canTrim ? { [state, id = meeting.id] in state.trim(id, from: $0, until: $1) } : nil
    }
    /// Why the recording can't be played, so a click on a line never fails silently.
    var audioNotice: String? {
        if meeting.audioDeleted { return "This meeting’s audio was deleted, by you or by the audio retention setting, so it can’t be played or transcribed again. The transcript and notes are kept." }
        if listedAudio?.isEmpty == true && meeting.status != .recording { return "This meeting’s audio files are missing from its folder. They may have been moved or deleted, so the meeting can’t be played or transcribed again. The transcript and notes are kept." }
        return nil
    }
    var lineActions: LineActions {
        LineActions(
            canSeek: canSeek,
            canRedo: canSeek && !isActive && !isTranscribing && state.redoingLineID == nil && !state.engine.busy && state.lineModel(for: meeting) != nil,
            languages: redoLanguages,
            canDetect: state.lineModel(for: meeting)?.languageMode == .several,
            seek: { play(audioFiles, at: $0.start) },
            redo: { state.retranscribe(meeting.id, line: $0, as: $1) },
            edit: { state.editLine(meeting.id, line: $0.id, text: $1) },
            trim: trimAction,
            keepFrom: meeting.keepFrom,
            keepUntil: meeting.keepUntil,
            nameMenu: isTranscribing || isActive ? nil : { block in AnyView(nameMenu(block)) })
    }
    /// Naming a voice relabels every line of that voice in the meeting (or just the turn) and learns it.
    func nameMenu(_ block: SpeakerBlock) -> some View {
        let first = block.segments[0]
        let voiceLines = first.voice.map { voice in Set(meeting.segments.filter { $0.source == "system" && $0.voice == voice }.map(\.id)) }
        let lines = voiceLines ?? Set(block.segments.map(\.id))
        let turn = Set(block.segments.map(\.id))
        return SpeakerMenuContent(state: state, label: { state.label(lines, in: meeting.id, as: $0) }, labelTurn: { state.label(turn, in: meeting.id, as: $0) },
                                  newPerson: { naming = Naming(lines: lines, person: Person(name: "")) }, current: first.person)
    }
    /// Suggestions from voice matching, AI notes and the user's own corrections, one quiet row each.
    @ViewBuilder var banners: some View {
        if let hint = meeting.voiceHints?.first, let person = state.person(hint.person) {
            InlineHint(symbol: "waveform", text: "Colleague \(hint.voice) sounds like \(person.name).",
                       action: ("Yes, It’s \(person.name.components(separatedBy: " ").first ?? person.name)", {
                           state.label(Set(meeting.segments.filter { $0.source == "system" && $0.voice == hint.voice }.map(\.id)), in: meeting.id, as: person.id)
                       }),
                       dismiss: { state.update(meeting.id) { $0.voiceHints = $0.voiceHints?.filter { $0 != hint } } })
                .transition(.opacity)
        }
        if let fixes = meeting.fixSuggestions, !fixes.isEmpty {
            InlineHint(symbol: "character.cursor.ibeam", text: "AI notes noticed misspelled names: " + fixes.map { "\($0.heard) → \($0.write)" }.joined(separator: ", ") + ". Fix them in this transcript and always write them this way?",
                       action: ("Fix", { state.applyFixes(fixes, to: meeting.id, remember: true) }),
                       dismiss: { state.update(meeting.id) { $0.fixSuggestions = nil } })
                .transition(.opacity)
        }
        if let suggestion = state.termSuggestion, suggestion.meetingID == meeting.id {
            if let fix = suggestion.fix {
                InlineHint(symbol: "character.cursor.ibeam", text: "Always write “\(fix.write)” instead of “\(fix.heard)”, here and in new transcripts?",
                           action: ("Always", { state.applyFixes([fix], to: meeting.id, remember: true); state.addTerms(suggestion.terms) }), dismiss: { state.termSuggestion = nil })
                    .transition(.opacity)
            } else {
                InlineHint(symbol: "text.badge.plus", text: "Add \(suggestion.terms.map { "“\($0)”" }.formatted(.list(type: .and))) to Names and terms, so it’s recognized next time?",
                           action: ("Add", { state.addTerms(suggestion.terms) }), dismiss: { state.termSuggestion = nil })
                    .transition(.opacity)
            }
        }
    }
    /// Languages a line can be transcribed again as: the chosen ones first, none for models that detect by themselves.
    var redoLanguages: [String] {
        guard let model = state.lineModel(for: meeting), model.languageMode != .automatic else { return [] }
        let chosen = state.preferences.languages.filter(model.languages.contains)
        return chosen.isEmpty ? model.languages.filter(["English", "Arabic", "French"].contains) : chosen
    }
    /// The line being heard at `position`, highlighted and kept in view while the meeting plays.
    func playingLine(at position: Double) -> UUID? {
        meeting.keptSegments.last { playback.sources.contains($0.source) && $0.start <= position + 0.15 && position < $0.end + 0.6 }?.id
    }

    // MARK: Audio

    var audioFiles: [URL] { listedAudio ?? [] }
    struct AudioFolder: Equatable { let id: UUID; let deleted: Bool; let status: MeetingStatus; let offscreen: Bool }
    func listAudio() -> [URL] {
        guard !meeting.audioDeleted else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(at: state.library.folder(meeting.id), includingPropertiesForKeys: nil)) ?? [])
            .filter { ["wav", "caf", "m4a", "mp3", "flac", "aiff", "ogg"].contains($0.pathExtension.lowercased()) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    func label(for url: URL) -> String {
        switch url.deletingPathExtension().lastPathComponent {
        case "microphone": return "You"
        case "system": return "Colleagues"
        default: return "Recording"
        }
    }
    func play(_ listed: [URL], at seconds: Double = 0) {
        // Tracks are compressed to FLAC after transcription, so a listing made before that names files that are gone.
        var urls = listed
        if urls.contains(where: { !FileManager.default.fileExists(atPath: $0.path) }) {
            let fresh = listAudio()
            listedAudio = fresh
            let names = Set(listed.map { $0.deletingPathExtension().lastPathComponent })
            urls = fresh.filter { names.contains($0.deletingPathExtension().lastPathComponent) }
        }
        guard !urls.isEmpty else {
            if let audioNotice { state.error = audioNotice }
            return
        }
        if Set(playback.sources) == Set(urls.map { $0.deletingPathExtension().lastPathComponent }) && playback.duration > 0 {
            playback.seek(seconds)
            if !playback.playing { playback.togglePause() }
            return
        }
        do { try playback.play(urls, at: seconds, from: playRange.from, until: playRange.until) }
        catch { state.error = "This recording could not be played: \(error.localizedDescription)" }
    }
    /// Plays from the time an Ask answer cited, once this meeting's audio is listed.
    func consumeSeek() {
        guard let seek = state.pendingSeek, seek.id == meeting.id, listedAudio != nil else { return }
        state.pendingSeek = nil
        tab = "Transcript"
        if canSeek { play(audioFiles, at: seek.seconds) }
    }
    /// The kept part of a trimmed meeting. An untrimmed end stays `nil`, so playback runs to the end of the audio.
    var playRange: (from: Double, until: Double?) {
        (meeting.keptRange.lowerBound, meeting.keepUntil == nil ? nil : meeting.keptRange.upperBound)
    }
    var copyNoun: String {
        switch tab {
        case "Transcript": return "transcript"
        case "My notes": return "my notes"
        case "Versus": return "comparison"
        default: return "AI notes"
        }
    }
    /// Checked on every render, so it never builds the text; `copyContent` does that once, on click.
    var nothingToCopy: Bool {
        switch tab {
        case "Transcript": return meeting.keptSegments.isEmpty
        case "My notes": return meeting.notes.isEmpty
        case "Versus": return versusRuns.isEmpty
        default: return meeting.summary.isEmpty
        }
    }
    func copyContent() {
        guard !nothingToCopy else { return }
        let text = switch tab {
        case "Transcript": meeting.transcript
        case "My notes": meeting.notes
        case "Versus": versusText
        default: meeting.shareableNotes
        }
        if tab == "AI notes" || tab == "My notes" { RichCopy.copy(markdown: text) } else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        copied = true
    }
    /// The comparison as shown: the same columns, with finished runs only.
    var versusText: String {
        let comparison = VersusComparison(columns: VersusComparison.columns(meeting: meeting, runs: versusRuns, job: nil, partial: []))
        let shown = versusHidden.map { hidden in comparison.columns.map(\.id).filter { !hidden.contains($0) } } ?? comparison.columns.prefix(4).map(\.id)
        return comparison.markdown(title: meeting.title, shown: Set(shown))
    }
}

/// The conversation map with a playhead that follows playback without redrawing the transcript around it.
private struct PlayheadMap: View {
    let segments: [TranscriptSegment]
    let duration: Double
    @ObservedObject var clock: AudioPlayback.Clock
    let showsPlayhead: Bool
    let seek: ((Double) -> Void)?
    let kept: ClosedRange<Double>?
    let trim: ((Double?, Double?) -> Void)?
    var body: some View {
        ConversationMap(segments: segments, duration: duration, position: showsPlayhead ? clock.position : nil, seek: seek, kept: kept, trim: trim)
    }
}

/// Play and pause, the scrubber, speed and close. Dragging moves the playhead freely; audio jumps there on release.
private struct PlayerBar: View {
    @ObservedObject var playback: AudioPlayback
    @ObservedObject var clock: AudioPlayback.Clock
    @State private var scrub: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        HStack(spacing: 8) {
            Button { playback.togglePause() } label: {
                Image(systemName: playback.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.orange)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            }
            .buttonStyle(ControlStyle(kind: .quiet, compact: true, square: true))
            .accessibilityLabel(playback.playing ? "Pause playback" : "Resume playback")
            .help(playback.playing ? "Pause playback" : "Resume playback")
            MonoLabel(playback.sources.map { $0 == "microphone" ? "You" : $0 == "system" ? "Colleagues" : "Recording" }.joined(separator: " + "))
                .lineLimit(1)
            Text(Meeting.timestamp(scrub ?? clock.position)).font(Theme.mono).monospacedDigit()
            Slider(value: Binding(get: { scrub ?? clock.position }, set: { scrub = $0 }), in: playback.start...max(playback.start + 1, playback.duration)) { editing in
                guard !editing, let target = scrub else { return }
                playback.seek(target)
                scrub = nil
            }
            .tint(Theme.orange).controlSize(.small).accessibilityLabel("Playback position")
            Text(Meeting.timestamp(playback.duration)).font(Theme.mono).foregroundStyle(Theme.secondary)
            Button { playback.cycleRate() } label: { Text("\(playback.rate.formatted(.number.precision(.fractionLength(0...2))))×").monospacedDigit() }
                .buttonStyle(ControlStyle(kind: .quiet, compact: true)).help("Playback speed").accessibilityLabel("Playback speed")
            Button { playback.stop() } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                .buttonStyle(ControlStyle(kind: .quiet, compact: true, square: true)).help("Close the player").accessibilityLabel("Stop playback")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .glassSurface(cornerRadius: Theme.radius)
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
    }
}

/// AI notes tab: call to action, loading, failure and the generated notes.
struct AnalysisView: View {
    @ObservedObject var state: AppState
    let meeting: Meeting
    var seek: ((Double) -> Void)?
    var analyzing: Bool { state.analyzingID == meeting.id }
    var failure: String? { state.analysisFailure?.id == meeting.id ? state.analysisFailure?.message : nil }
    var body: some View {
        if analyzing {
            VStack(spacing: 12) {
                DotProgress(value: nil, dots: 20).frame(width: 140, height: 6)
                Text("Analyzing the conversation…").font(.system(size: 14, weight: .medium))
                MonoLabel("\(state.preferences.template.name) · \(state.preferences.analysisModelName)")
                Button("Cancel") { state.cancelAnalysis() }.buttonStyle(ControlStyle(kind: .quiet, compact: true))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if meeting.summary.isEmpty {
            VStack(spacing: 16) {
                Image(systemName: "sparkles").font(.system(size: 24, weight: .light)).foregroundStyle(Theme.orange)
                Text("Turn this conversation into notes").font(.system(size: 18, weight: .semibold))
                Text("Summary, decisions, and action items for you and your colleagues.").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                if let failure { failureView(failure) }
                GlassControls {
                    HStack(spacing: 8) {
                        TemplatePicker(state: state)
                        analyzeButton
                    }
                }
                .padding(.top, 4)
                MonoLabel("Sends the transcript and your notes as text to \(state.preferences.analysisProviderName) · never audio")
            }
            .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 8) {
                        MonoLabel([meeting.analysisTemplate, meeting.analysisModel.map { $0.components(separatedBy: "/").last ?? $0 }, meeting.analyzedAt?.formatted(.dateTime.day().month(.abbreviated).hour().minute())].compactMap { $0 }.joined(separator: " · "))
                        Spacer()
                        GlassControls {
                            HStack(spacing: 8) {
                                TemplatePicker(state: state)
                                Button { state.analyze(meeting.id) } label: { Label("Re-analyze", systemImage: "arrow.clockwise") }
                                    .buttonStyle(ControlStyle(compact: true)).disabled(state.analyzingID != nil || meeting.keptSegments.isEmpty)
                            }
                        }
                    }
                    if let failure { failureView(failure) }
                    if meeting.notesStale == true {
                        Label("The transcript changed since this analysis. Re-analyze to update.", systemImage: "clock.arrow.circlepath").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    }
                    MarkdownNotes(text: meeting.summary, seek: seek).equatable().frame(maxWidth: Theme.readingWidth, alignment: .leading)
                }
                .padding(.horizontal, 24).padding(.vertical, 24).frame(maxWidth: .infinity, alignment: .leading)
                .thinScrollbars()
            }
        }
    }
    var analyzeButton: some View {
        Button { state.analyze(meeting.id) } label: { Label("Analyze with AI", systemImage: "sparkles") }
            .buttonStyle(ControlStyle(kind: .primary))
            .disabled(meeting.keptSegments.isEmpty || state.analyzingID != nil)
            .help(meeting.segments.isEmpty ? "Transcribe the meeting first" : meeting.keptSegments.isEmpty ? "No lines are left after trimming" : "Analyze with \(state.preferences.analysisModelName)")
    }
    func failureView(_ message: String) -> some View {
        let pane: SettingsPane? = SettingsPane.mentioned(in: message) ?? (message.contains("Settings") ? .analysis : nil)
        return InlineHint(symbol: "exclamationmark.circle.fill", text: message, action: pane.map { pane -> (title: String, run: () -> Void) in ("Open Settings", { state.showSettings(pane) }) })
            .frame(maxWidth: 460, alignment: .leading)
    }
}

/// Persistent analysis template selection.
struct TemplatePicker: View {
    @ObservedObject var state: AppState
    var body: some View {
        Menu {
            ForEach(state.preferences.templates) { template in
                Button { state.preferences.templateID = template.id; state.savePreferences() } label: {
                    if template.id == state.preferences.template.id { Label(template.name, systemImage: "checkmark") } else { Text(template.name) }
                }
            }
            Divider()
            Button("Edit Templates…") { state.showSettings(.analysis) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "text.badge.star").font(.system(size: 10))
                Text(state.preferences.template.name)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).opacity(0.6)
            }
        }
        .menuStyle(.button).buttonStyle(ControlStyle(compact: true)).menuIndicator(.hidden).fixedSize()
        .help("Analysis template")
    }
}

/// Move to a folder, or to a new one.
struct FolderMenu: View {
    @ObservedObject var state: AppState
    let meeting: Meeting
    @State private var naming = false
    @State private var name = ""
    var body: some View {
        Menu("Move to Folder") {
            Button { state.moveMeeting(meeting.id, to: nil) } label: { if meeting.folder == nil { Label("No Folder", systemImage: "checkmark") } else { Text("No Folder") } }
            if !state.preferences.folders.isEmpty { Divider() }
            ForEach(state.preferences.folders, id: \.self) { folder in
                Button { state.moveMeeting(meeting.id, to: folder) } label: { if meeting.folder == folder { Label(folder, systemImage: "checkmark") } else { Text(folder) } }
            }
            Divider()
            Button("New Folder…") { NewFolderPrompt.ask { name in if let folder = state.addFolder(name) { state.moveMeeting(meeting.id, to: folder) } } }
        }
    }
}

/// A small native prompt for a folder name.
enum NewFolderPrompt {
    @MainActor static func ask(title: String = "New Folder", initial: String = "", done: (String) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "Meetings in a folder are listed together in the library."
        let field = NSTextField(string: initial)
        field.placeholderString = "Folder name, e.g. Lameh"
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: initial.isEmpty ? "Create" : "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        done(field.stringValue)
    }
}
