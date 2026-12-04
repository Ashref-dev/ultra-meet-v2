import AppKit
import Combine
import ServiceManagement
import UniformTypeIdentifiers

enum SettingsPane: String, CaseIterable, Identifiable {
    case general, mode, recording, transcription, people, analysis, ask, integrations, storage, credits
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: return "General"
        case .mode: return "Mode"
        case .recording: return "Recording"
        case .transcription: return "Transcription"
        case .people: return "People"
        case .analysis: return "AI Analysis"
        case .ask: return "Ask"
        case .integrations: return "Integrations"
        case .storage: return "Storage"
        case .credits: return "Credits"
        }
    }
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .mode: return "switch.2"
        case .recording: return "mic"
        case .transcription: return "waveform"
        case .people: return "person.2"
        case .analysis: return "sparkles"
        case .ask: return "text.bubble"
        case .integrations: return "puzzlepiece.extension"
        case .storage: return "internaldrive"
        case .credits: return "info.circle"
        }
    }
}
struct AnalysisFailure: Equatable { let id: UUID; let message: String }

@MainActor
final class AppState: ObservableObject {
    @Published var meetings: [Meeting]
    @Published var preferences: Preferences
    @Published var people: [Person]
    @Published var selectedID: UUID?
    @Published var activeID: UUID?
    @Published var processingID: UUID?
    /// The recording being transcribed while it records.
    @Published var liveID: UUID?
    @Published var redoingLineID: UUID?
    /// The meeting whose voices are being identified again.
    @Published var identifyingID: UUID?
    /// Who the user says is on the next call, chosen in the panel before or during recording; cleared after Stop.
    @Published var nextParticipants: [UUID] = []
    @Published var nextGuests = 0
    @Published var termSuggestion: TermSuggestion?
    @Published var pendingID: UUID?
    @Published var analyzingID: UUID?
    @Published var analysisFailure: AnalysisFailure?
    @Published var renamedID: UUID?
    @Published var settingsPane: SettingsPane = .general
    @Published var queued: [UUID] = []
    /// Versus mode: models still to transcribe a meeting for comparison (see `compare`).
    @Published var versus: VersusJob?
    /// Bumped when a comparison run is saved or removed, so views reload runs from disk.
    @Published var versusRevision = 0
    /// The meeting whose audio is being compressed; its files are off limits until that finishes.
    var compactingID: UUID?
    let clock = ElapsedClock()
    @Published var error: String?
    @Published var search = ""
    @Published var starting = false
    @Published var stopping = false
    let library: MeetingLibrary
    let recorder = AudioRecorder()
    let engine: LocalEngine
    let updater = Updater()
    let calls = CallWatcher()
    let ask = AskSession()
    /// The library shows Ask instead of a meeting.
    @Published var showingAsk = false
    /// A meeting to play from a time once it is shown, from an Ask citation.
    @Published var pendingSeek: (id: UUID, seconds: Double)?
    /// The call app whose end is about to stop the recording, and when it will.
    @Published var endingCall: (name: String, at: Date)?
    var callEnd: CallEndDetector?
    var callTimer: Timer?
    var offeredCalls: Set<CallApp> = []
    /// Who Slack showed talking during a recording, kept until that meeting is transcribed.
    var huddles: [UUID: SlackHuddleSampler] = [:]
    var recordingClockFeed: SampleClock?
    var exportTasks: [UUID: Task<Void, Never>] = [:]
    /// Keeps the app's windows out of screen sharing; set by the application delegate.
    var applyWindowPrivacy: () -> Void = {}
    private var hotKey: GlobalHotKey?
    var recordingTimer: Timer?
    var startupTask: Task<Void, Never>?
    var operationTask: Task<Void, Never>?
    var analysisTask: Task<Void, Never>?
    var preparingToQuit = false
    /// Reads the OpenRouter key; tests replace it so they never touch the real Keychain.
    var readKey: () -> String = Keychain.read
    var readCloud: () -> SuperwhisperCredentials? = SuperwhisperCredentials.stored
    var readAskKey: (AskProvider) -> String? = { $0.storedKey() }
    /// Window routing, provided by the application delegate.
    var showMeeting: (UUID?) -> Void = { _ in }
    var showSettings: (SettingsPane) -> Void = { _ in }
    var showSetup: () -> Void = {}
    private var subscriptions = Set<AnyCancellable>()
    private var retentionTimer: Timer?
    var active: Meeting? { meetings.first { $0.id == activeID } }
    var selected: Meeting? { meetings.first { $0.id == selectedID } }
    var isWorking: Bool { processingID != nil || engine.busy || !queued.isEmpty }
    var canStart: Bool { activeID == nil && !starting && startupTask == nil && !preparingToQuit }
    func isProtected(_ id: UUID) -> Bool {
        id == activeID || id == processingID || id == liveID || id == pendingID || id == compactingID || id == identifyingID || queued.contains(id)
            || (versus?.meetingID == id && versus?.isRunning == true)
            || (redoingLineID != nil && meetings.first(where: { $0.id == id })?.segments.contains(where: { $0.id == redoingLineID }) == true)
    }

    init(root: URL? = nil) throws {
        library = try MeetingLibrary(root: root)
        preferences = try library.loadPreferences()
        let snapshot = try library.snapshot()
        meetings = snapshot.meetings
        var warnings = snapshot.warnings
        do { people = try library.loadPeople() }
        catch {
            people = []
            warnings.append("Your People list couldn’t be read, so it starts empty. The file is kept as people-unreadable.json in the library. \(error.localizedDescription)")
            library.setAsideUnreadablePeople()
        }
        self.error = warnings.isEmpty ? nil : warnings.joined(separator: "\n\n")
        engine = LocalEngine(root: library.root)
        engine.cloudConnected = preferences.cloudConnected
        library.clearScratch()
        for index in meetings.indices where [.importing, .recording, .processing].contains(meetings[index].status) {
            meetings[index] = library.recover(meetings[index])
            try library.save(meetings[index])
        }
        selectedID = meetings.first?.id
        recorder.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &subscriptions)
        engine.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &subscriptions)
        updater.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &subscriptions)
        recorder.onError = { [weak self] message in self?.captureFailed(message) }
        try applyRetention()
        retentionTimer = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                do { try self.applyRetention() }
                catch { self.error = "Audio retention cleanup failed: \(error.localizedDescription)" }
            }
        }
        if let retentionTimer { RunLoop.main.add(retentionTimer, forMode: .common) }
    }
    deinit { retentionTimer?.invalidate() }
    func update(_ id: UUID, change: (inout Meeting) -> Void) {
        guard let index = meetings.firstIndex(where: { $0.id == id }) else { return }
        change(&meetings[index])
        do { try library.save(meetings[index]) } catch { self.error = "Could not save this meeting: \(error.localizedDescription)" }
        if preferences.exportFolder != nil && meetings[index].status == .ready { scheduleExport(id) }
    }
    func open(_ id: UUID, at seconds: Double?) {
        showingAsk = false
        selectedID = id
        if let seconds { pendingSeek = (id, seconds) }
        showMeeting(id)
    }
    func rename(_ id: UUID, to title: String) {
        update(id) { $0.title = title; $0.titleEdited = true }
    }
    func savePreferences() {
        do {
            try library.savePreferences(preferences)
            try applyRetention()
            if let app = NSApp {
                app.appearance = preferences.appearance == "light" ? NSAppearance(named: .aqua) : preferences.appearance == "dark" ? NSAppearance(named: .darkAqua) : nil
            }
            applyGlobalShortcut()
            applyWindowPrivacy()
            applyCallWatching()
        } catch { self.error = error.localizedDescription }
    }
    /// Control-Option-Command-R toggles recording from any app. Registered only in the running app, never in tests.
    func applyGlobalShortcut() {
        guard Notifier.available else { return }
        if preferences.globalShortcut, hotKey == nil {
            hotKey = GlobalHotKey { [weak self] in
                guard let self else { return }
                if self.activeID != nil { self.stopRecording() } else { self.startRecording() }
            }
        } else if !preferences.globalShortcut {
            hotKey = nil
        }
    }
    func saveOpenRouterKey(_ key: String) throws {
        try Keychain.save(key)
    }
    var me: Person? { people.first(where: \.isMe) }
    var colleagues: [Person] { people.filter { !$0.isMe } }
    func person(_ id: UUID?) -> Person? { id.flatMap { id in people.first { $0.id == id } } }
    /// Adds or updates a person. Only one person is the recorder; a renamed person is renamed in every transcript.
    func savePerson(_ person: Person) {
        var person = person
        person.name = person.name.trimmingCharacters(in: .whitespacesAndNewlines)
        person.aliases = person.aliases.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !person.name.isEmpty else { return }
        person.updatedAt = Date()
        let renamed = people.first { $0.id == person.id }.map { $0.name != person.name } ?? false
        if person.isMe { for index in people.indices where people[index].id != person.id { people[index].isMe = false } }
        if let index = people.firstIndex(where: { $0.id == person.id }) { people[index] = person } else { people.append(person) }
        people.sort { ($0.isMe ? 0 : 1, $0.name.localizedLowercase) < ($1.isMe ? 0 : 1, $1.name.localizedLowercase) }
        persistPeople()
        guard renamed else { return }
        for meeting in meetings where meeting.segments.contains(where: { $0.person == person.id }) {
            update(meeting.id) { meeting in
                meeting.segments = meeting.segments.map { line in
                    var line = line
                    if line.person == person.id { line.name = person.name }
                    return line
                }
            }
        }
    }
    /// Forgets a person and their voiceprint. Transcripts keep the name they were labeled with.
    func removePerson(_ id: UUID) {
        people.removeAll { $0.id == id }
        persistPeople()
    }
    func persistPeople() {
        do { try library.savePeople(people) } catch { self.error = "Your People list couldn’t be saved: \(error.localizedDescription)" }
    }
    func saveCloud(_ credentials: SuperwhisperCredentials?) throws {
        if let credentials { try credentials.save() } else { try SuperwhisperCredentials.remove() }
        preferences.cloudConnected = credentials != nil
        engine.cloudConnected = preferences.cloudConnected
        savePreferences()
    }
    func setLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            refreshLoginStatus()
            savePreferences()
        } catch { self.error = "Could not change launch at login: \(error.localizedDescription)" }
    }
    func refreshLoginStatus() {
        let status = SMAppService.mainApp.status
        preferences.launchAtLogin = status == .enabled || status == .requiresApproval
    }
    func applyRetention() throws {
        for index in meetings.indices where !isProtected(meetings[index].id) && meetings[index].audioExpired(after: preferences.retentionDays, now: Date()) {
            try library.removeAudio(meetings[index].id)
            meetings[index].audioDeleted = true
            try library.save(meetings[index])
        }
    }
    func deleteMeeting(_ id: UUID) {
        guard !isProtected(id) else { return }
        do {
            try FileManager.default.trashItem(at: library.folder(id), resultingItemURL: nil)
            meetings.removeAll { $0.id == id }
            if selectedID == id { selectedID = meetings.first?.id }
        } catch { self.error = error.localizedDescription }
    }
    func deleteAudio(_ id: UUID) {
        guard !isProtected(id) else { return }
        do { try library.removeAudio(id); update(id) { $0.audioDeleted = true } }
        catch { self.error = error.localizedDescription }
    }
    /// Saves a meeting as Markdown (optionally with Obsidian properties), Word, subtitles or plain text.
    func export(_ meeting: Meeting, format: ExportFormat = .markdown, frontmatter: Bool = false) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = MeetingExport.fileName(meeting, format: format)
        panel.allowedContentTypes = [UTType(filenameExtension: format.fileExtension) ?? .plainText]
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = format == .markdown ? Data(MeetingExport.markdown(meeting, frontmatter: frontmatter).utf8) : try MeetingExport.data(meeting, format: format)
            try data.write(to: url, options: .atomic)
        } catch { self.error = "This meeting couldn’t be exported: \(error.localizedDescription)" }
    }
    // MARK: Folders
    func moveMeeting(_ id: UUID, to folder: String?) {
        update(id) { $0.folder = folder }
    }
    func addFolder(_ name: String) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        if let existing = preferences.folders.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { return existing }
        preferences.folders.append(name)
        preferences.folders.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        savePreferences()
        return name
    }
    func renameFolder(_ old: String, to new: String) {
        let new = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty, new != old, !preferences.folders.contains(new) else { return }
        preferences.folders = preferences.folders.map { $0 == old ? new : $0 }.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        savePreferences()
        for meeting in meetings where meeting.folder == old { update(meeting.id) { $0.folder = new } }
    }
    /// Removes the folder only; its meetings stay in the library, outside any folder.
    func removeFolder(_ name: String) {
        preferences.folders.removeAll { $0 == name }
        savePreferences()
        for meeting in meetings where meeting.folder == name { update(meeting.id) { $0.folder = nil } }
    }
    func importAudio() {
        guard canStart else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importAudio(from: url)
    }
    /// Imports one audio file as a meeting and transcribes it; used by Import Audio and by dropping a file on the library.
    func importAudio(from url: URL) {
        guard canStart else { return }
        do {
            var meeting = Meeting(title: url.deletingPathExtension().lastPathComponent)
            meeting.model = preferences.transcriptionModel
            meeting.source = .microphone
            meeting.status = .importing
            meeting.titleEdited = false
            try library.save(meeting)
            meetings.insert(meeting, at: 0)
            selectedID = meeting.id
            starting = true
            pendingID = meeting.id
            let destination = library.folder(meeting.id).appendingPathComponent("imported.wav")
            startupTask = Task {
                defer { pendingID = nil; starting = false; startupTask = nil }
                do {
                    let conversion = Task.detached(priority: .userInitiated) { try AudioImport.convert(source: url, destination: destination) }
                    let duration = try await withTaskCancellationHandler(operation: { try await conversion.value }, onCancel: { conversion.cancel() })
                    update(meeting.id) { $0.duration = duration; $0.status = .interrupted }
                    try Task.checkCancellation()
                    if !preparingToQuit { transcribe(meeting.id) }
                } catch is CancellationError {
                    update(meeting.id) {
                        if $0.status == .importing { $0.captureError = "Audio import did not finish." }
                        $0.status = .interrupted
                        $0.error = "Import cancelled. Retained audio remains on this Mac."
                    }
                } catch {
                    update(meeting.id) { $0.status = .failed; $0.captureError = "Audio import did not finish."; $0.error = error.localizedDescription }
                    self.error = "Could not import audio: \(error.localizedDescription)"
                }
            }
        } catch { self.error = error.localizedDescription }
    }
}

/// Seconds recorded so far. It ticks twice a second, so it lives outside `AppState`: only the views that show the
/// time redraw, not every view observing the app.
@MainActor
final class ElapsedClock: ObservableObject {
    @Published var seconds: Double = 0
}
