import Foundation

enum MeetingStatus: String, Codable { case importing, recording, processing, ready, failed, interrupted }
enum AudioSource: String, Codable, CaseIterable, Identifiable {
    case both, microphone, system
    var id: String { rawValue }
    var label: String {
        switch self {
        case .both: return "You + colleagues"
        case .microphone: return "Only you (microphone)"
        case .system: return "Only colleagues (Mac audio)"
        }
    }
    var usesMicrophone: Bool { self != .system }
    var usesSystemAudio: Bool { self != .microphone }
    static func from(microphone: Bool, system: Bool) -> AudioSource? {
        switch (microphone, system) {
        case (true, true): return .both
        case (true, false): return .microphone
        case (false, true): return .system
        case (false, false): return nil
        }
    }
}
enum LanguageMode {
    /// Recognizes each sentence as one of the chosen languages; none chosen detects any it knows.
    case several
    /// Transcribes everything in one chosen language.
    case one
    /// Detects the language by itself; the choice doesn't apply.
    case automatic
}

/// Speech models. Raw values name the model folder and are stored in preferences and meetings; never rename one.
/// All run on this Mac except `scribe`, which uploads the audio to ElevenLabs through Superwhisper.
enum ASRModel: String, Codable, CaseIterable, Identifiable {
    case best, large, small
    case whisperTurbo = "whisper-turbo", cohere, cohereArabic = "cohere-arabic", parakeet, granite, voxtral
    case scribe
    var id: String { rawValue }
    var isCloud: Bool { self == .scribe }

    private struct Spec {
        let name: String
        let maker: String
        let size: String
        /// Peak memory footprint and wall time for the 1-minute synthetic meeting in `scripts/eval`, model load included.
        let memoryGB: Double
        let minuteSeconds: Int
        let mode: LanguageMode
        let languages: [String]
    }
    private var spec: Spec {
        switch self {
        case .best: return Spec(name: "Best", maker: "Qwen3-ASR 1.7B", size: "4.1 GB", memoryGB: 5.5, minuteSeconds: 12, mode: .several, languages: Self.qwen)
        case .large: return Spec(name: "Balanced", maker: "Qwen3-ASR 1.7B, 8-bit", size: "2.3 GB", memoryGB: 3.9, minuteSeconds: 9, mode: .several, languages: Self.qwen)
        case .small: return Spec(name: "Fast", maker: "Qwen3-ASR 0.6B", size: "1 GB", memoryGB: 2.2, minuteSeconds: 6, mode: .several, languages: Self.qwen)
        case .whisperTurbo: return Spec(name: "Whisper Large v3 Turbo", maker: "OpenAI", size: "1.6 GB", memoryGB: 2.9, minuteSeconds: 24, mode: .several, languages: Self.whisper)
        case .cohere: return Spec(name: "Cohere Transcribe", maker: "Cohere", size: "2.4 GB", memoryGB: 3.1, minuteSeconds: 8, mode: .one, languages: ["English", "Arabic", "French", "Spanish", "German", "Italian", "Portuguese", "Dutch", "Polish", "Greek", "Chinese", "Japanese", "Korean", "Vietnamese"])
        case .cohereArabic: return Spec(name: "Cohere Transcribe Arabic", maker: "Cohere", size: "2.4 GB", memoryGB: 3.1, minuteSeconds: 8, mode: .one, languages: ["Arabic", "English"])
        case .parakeet: return Spec(name: "Parakeet TDT v3", maker: "NVIDIA", size: "2.5 GB", memoryGB: 4.3, minuteSeconds: 6, mode: .automatic, languages: ["English", "French", "Spanish", "German", "Italian", "Portuguese", "Dutch", "Polish", "Russian", "Ukrainian", "Swedish", "Danish", "Finnish", "Greek", "Czech", "Slovak", "Slovenian", "Croatian", "Bulgarian", "Romanian", "Hungarian", "Estonian", "Latvian", "Lithuanian", "Maltese"])
        case .granite: return Spec(name: "Granite Speech 4.0", maker: "IBM", size: "2.9 GB", memoryGB: 5.7, minuteSeconds: 9, mode: .automatic, languages: ["English", "French", "German", "Spanish", "Portuguese", "Japanese"])
        case .voxtral: return Spec(name: "Voxtral Mini Realtime", maker: "Mistral", size: "3.2 GB", memoryGB: 7.0, minuteSeconds: 39, mode: .automatic, languages: ["English", "Arabic", "French", "Spanish", "German", "Italian", "Portuguese", "Dutch", "Russian", "Hindi", "Chinese", "Japanese", "Korean"])
        case .scribe: return Spec(name: "ElevenLabs Scribe v2", maker: "ElevenLabs via Superwhisper", size: "Cloud", memoryGB: 0, minuteSeconds: 3, mode: .several, languages: Self.whisper)
        }
    }
    var name: String { spec.name }
    /// The model itself, for a meeting's header: "Qwen3-ASR 1.7B, 8-bit" rather than "Balanced".
    var fullName: String {
        switch self {
        case .best, .large, .small: return maker
        default: return name
        }
    }
    var maker: String { spec.maker }
    var size: String { spec.size }
    var memoryGB: Double { spec.memoryGB }
    var minuteSeconds: Int { spec.minuteSeconds }
    var languageMode: LanguageMode { spec.mode }
    var languages: [String] { spec.languages }

    static func recommended(forMemory bytes: UInt64) -> ASRModel {
        let gigabytes = Double(bytes) / 1_073_741_824
        return gigabytes < 12 ? .small : gigabytes < 16 ? .large : .best
    }
    private static let qwen = ["English", "Arabic", "French", "Spanish", "German", "Italian", "Portuguese", "Dutch", "Turkish", "Russian", "Hindi", "Persian", "Chinese", "Cantonese", "Japanese", "Korean", "Indonesian", "Malay", "Thai", "Vietnamese", "Filipino", "Swedish", "Danish", "Finnish", "Polish", "Czech", "Greek", "Romanian", "Hungarian", "Macedonian"]
    private static let whisper = ["English", "Arabic", "French", "Spanish", "German", "Italian", "Portuguese", "Dutch", "Turkish", "Russian", "Hindi", "Persian", "Chinese", "Cantonese", "Japanese", "Korean", "Indonesian", "Malay", "Thai", "Vietnamese", "Tagalog", "Swedish", "Danish", "Finnish", "Polish", "Czech", "Greek", "Romanian", "Hungarian", "Macedonian", "Catalan", "Hebrew", "Ukrainian", "Tamil", "Norwegian", "Urdu", "Croatian", "Bulgarian", "Lithuanian", "Latin", "Maori", "Malayalam", "Welsh", "Slovak", "Telugu", "Latvian", "Bengali", "Serbian", "Azerbaijani", "Slovenian", "Kannada", "Estonian", "Breton", "Basque", "Icelandic", "Armenian", "Nepali", "Mongolian", "Bosnian", "Kazakh", "Albanian", "Swahili", "Galician", "Marathi", "Punjabi", "Sinhala", "Khmer", "Shona", "Yoruba", "Somali", "Afrikaans", "Occitan", "Georgian", "Belarusian", "Tajik", "Sindhi", "Gujarati", "Amharic", "Yiddish", "Lao", "Uzbek", "Faroese", "Haitian Creole", "Pashto", "Turkmen", "Nynorsk", "Maltese", "Sanskrit", "Luxembourgish", "Myanmar", "Tibetan", "Malagasy", "Assamese", "Tatar", "Hawaiian", "Lingala", "Hausa", "Bashkir", "Javanese", "Sundanese"]
}
struct TranscriptSegment: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var start: Double
    var end: Double
    var text: String
    var source: String
    var language: String?
    /// How sure the recognizer was of the words, 0 to 1. Missing for transcripts made before 0.6.
    var confidence: Double?
    /// Which voice of its track spoke, from 1, when voice identification told several apart. Numbers hold within one
    /// meeting only.
    var voice: Int?
    /// The person in People this line was matched to, and their name when it was matched, so transcripts read the
    /// same even if the person is later removed.
    var person: UUID?
    var name: String?
    /// Microphone audio is the person recording; Mac audio is everyone else on the call.
    var speaker: String {
        switch source {
        case "microphone": return "You"
        case "system": return name ?? voice.map { "Colleague \($0)" } ?? "Colleagues"
        default: return name ?? voice.map { "Speaker \($0)" } ?? "Speaker"
        }
    }
    /// Lines the recognizer read with low confidence are marked so people check them, and the AI treats them with care.
    var isUncertain: Bool { (confidence ?? 1) < 0.6 }
    var languageCode: String? {
        guard let language else { return nil }
        return ["English": "EN", "Arabic": "AR", "French": "FR", "Spanish": "ES", "German": "DE", "Italian": "IT", "Portuguese": "PT", "Turkish": "TR", "Chinese": "ZH", "Cantonese": "YUE", "Japanese": "JA", "Korean": "KO", "Persian": "FA", "Hindi": "HI"][language] ?? String(language.prefix(2)).uppercased()
    }
    var duration: Double { max(0, end - start) }
    var isRightToLeft: Bool {
        if let language, ["Arabic", "Hebrew", "Persian", "Urdu"].contains(language) { return true }
        return text.unicodeScalars.first { $0.properties.isAlphabetic }.map { (0x0590...0x08FF).contains($0.value) } ?? false
    }
}
struct Meeting: Codable, Identifiable {
    var id = UUID()
    var title: String
    var createdAt = Date()
    var duration: Double = 0
    var status: MeetingStatus = .recording
    var source: AudioSource = .both
    var model: ASRModel = .best
    var segments: [TranscriptSegment] = []
    var notes = ""
    var summary = ""
    var error: String?
    var captureError: String?
    var audioDeleted = false
    var notesStale: Bool?
    /// `false` for automatically named meetings, which AI analysis may rename. Legacy meetings (`nil`) keep their names.
    var titleEdited: Bool?
    var analysisTemplate: String?
    var analysisModel: String?
    var analyzedAt: Date?
    /// The part of the recording that counts, in seconds; `nil` is the start or the end. Lines outside it are left out
    /// of the transcript, AI analysis, export and copy, but audio and lines are kept, so a trim can always be undone.
    var keepFrom: Double?
    var keepUntil: Double?
    /// People the user said are on the call, and how many others; they guide voice identification and AI notes.
    var participants: [UUID]?
    var guests: Int?
    var voiceHints: [VoiceHint]?
    var folder: String?
    /// What the export folder last received, so a copy the user edited there is never overwritten.
    var exportHash: String?
    var exportFile: String?
    /// Something worth knowing about how this meeting was processed, for example a fallback to the local model.
    var notice: String?
    /// Spellings AI notes suggested for this transcript, waiting for the user.
    var fixSuggestions: [SpellingFix]?

    static func automaticTitle(_ date: Date = Date()) -> String {
        "Meeting · " + date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    }
    /// Stores AI notes; renames only meetings the user never named themselves.
    mutating func apply(_ analysis: MeetingAnalysis, template: String, model: String, at date: Date = Date()) {
        summary = analysis.notes
        notesStale = false
        analysisTemplate = template
        analysisModel = model
        analyzedAt = date
        if titleEdited == false, let title = analysis.title { self.title = title }
    }
    mutating func replaceTranscript(_ replacement: [TranscriptSegment]) {
        if replacement != segments { notesStale = !summary.isEmpty }
        segments = replacement
    }
    var isTrimmed: Bool { keepFrom != nil || keepUntil != nil }
    /// The whole recording: its measured length, or the end of the last line when that is later.
    var length: Double { max(duration, segments.map(\.end).max() ?? 0) }
    /// The kept part, always inside the recording and never reversed, even when saved bounds are out of range.
    var keptRange: ClosedRange<Double> {
        let end = length
        let start = min(max(0, keepFrom ?? 0), end)
        return start...max(start, min(keepUntil ?? end, end))
    }
    /// Lines that start inside the kept part. A line that starts exactly where the kept part ends is left out, so
    /// "End Meeting Here" never keeps the line right after it.
    var keptSegments: [TranscriptSegment] { kept(segments) }
    /// The given lines that fall in the kept part, for this meeting's transcript or another model's (Versus mode).
    func kept(_ lines: [TranscriptSegment]) -> [TranscriptSegment] {
        guard isTrimmed else { return lines }
        let range = keptRange
        return lines.filter { $0.start >= range.lowerBound && (keepUntil == nil || $0.start < range.upperBound) }
    }
    var keptDuration: Double { isTrimmed ? keptRange.upperBound - keptRange.lowerBound : duration }
    /// Keeps only `from` to `until`. `nil`, or a bound within a second of the start or the end, means the start or the
    /// end; a trim that would keep nothing is ignored. Like any transcript change, it puts AI notes out of date.
    mutating func trim(from: Double?, until: Double?) {
        let end = length
        let start = from.flatMap { $0 > 1 ? $0 : nil }
        let stop = until.flatMap { $0 < end - 1 ? $0 : nil }
        guard (stop ?? end) > (start ?? 0) else { return }
        if start != keepFrom || stop != keepUntil { notesStale = !summary.isEmpty }
        keepFrom = start
        keepUntil = stop
    }
    var transcript: String { keptSegments.map { "[\(Self.timestamp($0.start))] \($0.speaker): \($0.text)" }.joined(separator: "\n") }
    /// Seconds spoken by each side, measured from the transcript so it matches what was said, not room noise.
    var talkTime: (you: Double, colleagues: Double) {
        keptSegments.reduce(into: (you: 0.0, colleagues: 0.0)) { total, segment in
            if segment.source == "system" { total.colleagues += segment.duration } else { total.you += segment.duration }
        }
    }
    var languages: [String] {
        keptSegments.compactMap(\.language).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    }
    /// What AI analysis reads: who is who, how much each side spoke, then the transcript with unsure lines marked.
    var analysisInput: String { analysisInput(AnalysisContext()) }
    func analysisInput(_ context: AnalysisContext) -> String {
        let kept = keptSegments
        let time = talkTime
        let total = max(1, time.you + time.colleagues)
        var header = ["Recorded \(createdAt.formatted(date: .complete, time: .shortened)), \(Self.timestamp(keptDuration)) long."]
        if let me = context.me { header.append("The recorder (\"You\") is \(me.describedForNotes).") }
        if !context.participants.isEmpty || (context.guests ?? 0) > 0 {
            var line = "On the call, as the recorder said: " + context.participants.map(\.describedForNotes).joined(separator: "; ")
            if let guests = context.guests, guests > 0 { line += (context.participants.isEmpty ? "" : "; plus ") + (guests == 1 ? "1 other person" : "\(guests) other people") }
            header.append(line + ".")
        }
        let others = context.people.filter { person in !person.isMe && !context.participants.contains { $0.id == person.id } }
        if !others.isEmpty { header.append("Other people the recorder works with, for spelling and context: " + others.prefix(30).map(\.describedForNotes).joined(separator: "; ") + ".") }
        if !context.terms.isEmpty { header.append("Names and terms, spelled as the recorder wants: \(context.terms.joined(separator: ", ")).") }
        if Set(kept.map(\.source)).count > 1 || kept.contains(where: { $0.source == "system" }) {
            header.append("Talk time: You \(Self.timestamp(time.you)) (\(Int((time.you / total * 100).rounded()))%), Colleagues \(Self.timestamp(time.colleagues)) (\(Int((time.colleagues / total * 100).rounded()))%).")
        }
        let speakers = talkTimeBySpeaker
        if speakers.count > 1 { header.append("Talk time by speaker: " + speakers.map { "\($0.name) \(Self.timestamp($0.seconds))" }.joined(separator: ", ") + ".") }
        if !languages.isEmpty { header.append("Languages heard: \(languages.joined(separator: ", ")).") }
        if !notes.isEmpty { header.append("Notes the recorder typed during the meeting:\n\(notes)") }
        let lines = kept.map { "[\(Self.timestamp($0.start))] \($0.speaker): \($0.text)\($0.isUncertain ? " [unclear]" : "")" }
        return header.joined(separator: "\n") + "\n\nTranscript:\n" + lines.joined(separator: "\n")
    }
    /// Seconds per label ("You", "Mohamed", "Colleague 2"), longest first; equal times in order of first speaking.
    var talkTimeBySpeaker: [(name: String, seconds: Double)] {
        var order: [String] = []
        var seconds: [String: Double] = [:]
        for line in keptSegments {
            if seconds[line.speaker] == nil { order.append(line.speaker) }
            seconds[line.speaker, default: 0] += line.duration
        }
        return order.enumerated().sorted { a, b in
            let (x, y) = (seconds[a.element] ?? 0, seconds[b.element] ?? 0)
            return x == y ? a.offset < b.offset : x > y
        }.map { (name: $0.element, seconds: seconds[$0.element] ?? 0) }
    }
    var shareableNotes: String {
        (notesStale == true ? "> These notes belong to an earlier transcription.\n\n" : "") + summary
    }
    var markdown: String {
        var sections = ["# \(title)", "\(createdAt.formatted(date: .complete, time: .shortened)) · \(Self.timestamp(keptDuration))"]
        if !summary.isEmpty { sections += ["## Meeting notes", shareableNotes] }
        if !notes.isEmpty { sections += ["## My notes", notes] }
        sections += ["## Transcript", transcript]
        return sections.joined(separator: "\n\n") + "\n"
    }
    func audioExpired(after days: Int, now: Date) -> Bool {
        days > 0 && status == .ready && captureError == nil && !audioDeleted && now.timeIntervalSince(createdAt) >= Double(days) * 86400
    }
    static func timestamp(_ seconds: Double) -> String {
        let value = max(0, Int(seconds))
        return value >= 3600 ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60) : String(format: "%02d:%02d", value / 60, value % 60)
    }
}
/// Who the AI notes should know about for one meeting.
struct AnalysisContext {
    var me: Person?
    var participants: [Person] = []
    var guests: Int?
    var people: [Person] = []
    var terms: [String] = []
}
struct AnalysisTemplate: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var prompt: String
    static let defaults: [AnalysisTemplate] = [
        .init(name: "Meeting notes", prompt: "Summarize what was discussed, the decisions that were made, and what happens next. Be concise and concrete."),
        .init(name: "Sales call", prompt: "Focus on the prospect: needs, pain points, objections, budget, timeline, decision makers, buying signals, risks, and the agreed next steps."),
        .init(name: "Technical sync", prompt: "Focus on technical decisions, architecture trade-offs, risks, blockers, estimates, and who owns each engineering task."),
        .init(name: "One-on-one", prompt: "Focus on feedback given and received, goals, blockers, wellbeing, and the commitments each person made.")
    ]
}
enum AnalysisProvider: String, Codable { case openRouter = "openrouter", superwhisper }
/// The two ways Ultra Transcribe runs. Local: speech models on this Mac and AI notes through the user's OpenRouter
/// key. Superwhisper: the audio goes to ElevenLabs Scribe and the notes to a language model of the user's Superwhisper
/// plan, both through Superwhisper's API with the credentials in the Keychain (see `SuperwhisperCredentials`).
enum AppMode: String, Codable, CaseIterable, Identifiable {
    case local, superwhisper
    var id: String { rawValue }
    var title: String { self == .local ? "On this Mac" : "Superwhisper cloud" }
}
/// A spelling the transcript should always use: every whole-word `heard` becomes `write`.
struct SpellingFix: Codable, Hashable, Identifiable {
    var id = UUID()
    var heard: String
    var write: String
}

struct Preferences: Codable, Equatable {
    var mode = AppMode.local
    /// The local speech model: used in Local mode, and in Superwhisper mode when `fallbackToLocal` steps in.
    var model: ASRModel = .best
    var source: AudioSource = .both
    var retentionDays = 7
    var launchAtLogin = false
    var appearance = "system"
    /// Languages people speak in meetings, in order of choice. Each model uses the ones it supports: see `spokenLanguages`.
    var languages: [String] = []
    var vocabulary = ""
    var replacements: [SpellingFix] = []
    var openRouterModel = "google/gemini-2.5-flash"
    var superwhisperModel = "claude-haiku-5-5"
    var superwhisperModelName = "Haiku 5.5"
    /// Superwhisper credentials are in the Keychain. Remembered here so launch never reads the Keychain.
    var cloudConnected = false
    var templates = AnalysisTemplate.defaults
    var templateID: UUID?
    /// Transcribe during the meeting, so the transcript is ready seconds after Stop.
    var liveTranscription = true
    /// Control-Option-Command-R starts or stops recording from any app.
    var globalShortcut = true
    var notifyWhenReady = true
    /// Sends the transcript to OpenRouter as soon as a meeting is transcribed. Off unless the user turns it on.
    var analyzeAfterTranscription = false
    /// The microphone that records You, as a Core Audio device UID; nil picks one automatically (see `AudioDevice.microphone`).
    var microphone: String?
    /// The input channel of the chosen microphone, 0-based, for interfaces with several inputs.
    var microphoneChannel: Int?
    var checkForUpdates = true
    /// Becomes true once the first-run setup is finished or skipped.
    var setupDone = false
    /// Superwhisper mode only: when Scribe can't transcribe a meeting, the local model does, if it is downloaded.
    var fallbackToLocal = true
    /// Tells colleagues apart by voice on this Mac and names the ones in People.
    var identifyVoices = true
    /// Offers to record when a call app starts using the microphone.
    var detectCalls = true
    /// Stops recording when the call app hangs up, or after a long silence.
    var stopWhenCallEnds = true
    /// Reads who is in a Slack huddle and who is talking, through Accessibility.
    var slackNames = false
    /// Takes the title and attendees of the calendar event happening now.
    var useCalendar = false
    /// Keeps the app's windows out of screen sharing, recordings and screenshots.
    var hideFromScreenSharing = true
    /// Lets AI notes suggest spellings for misheard names, from People and Names and terms.
    var suggestFixes = true
    /// A folder (for example an Obsidian vault) that receives a Markdown copy of every finished meeting.
    var exportFolder: String?
    var folders: [String] = []
    /// Who answers Ask: the user's own key or signed-in CLI, never the Superwhisper plan.
    var askProvider = AskProvider.openRouter
    var askModel = ""

    var template: AnalysisTemplate { templates.first { $0.id == templateID } ?? templates.first ?? AnalysisTemplate.defaults[0] }
    /// The model that transcribes new meetings in the current mode.
    var transcriptionModel: ASRModel { mode == .superwhisper ? .scribe : model }
    var analysisProvider: AnalysisProvider { mode == .superwhisper ? .superwhisper : .openRouter }
    var analysisModel: String { analysisProvider == .superwhisper ? superwhisperModel : openRouterModel }
    var analysisModelName: String { analysisProvider == .superwhisper ? superwhisperModelName : openRouterModel.components(separatedBy: "/").last ?? openRouterModel }
    var analysisProviderName: String { analysisProvider == .superwhisper ? "Superwhisper" : "OpenRouter" }
    /// What `model` is told: every chosen language it knows, the first of them for one-language models, none for
    /// models that detect the language themselves.
    var spokenLanguages: [String] { spokenLanguages(for: model) }
    func spokenLanguages(for model: ASRModel) -> [String] {
        let usable = languages.filter(model.languages.contains)
        switch model.languageMode {
        case .several: return usable
        case .one: return Array(usable.prefix(1))
        case .automatic: return []
        }
    }
    var terms: [String] {
        vocabulary.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// `analysisProvider` and `model == .scribe` were how 0.7.3 chose the cloud; they become Superwhisper mode.
    private enum LegacyKeys: String, CodingKey { case language, analysisProvider }
    init() {}
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let legacyValues = try? decoder.container(keyedBy: LegacyKeys.self)
        let defaults = Preferences()
        let storedModel = values.value(.model, or: defaults.model)
        model = storedModel.isCloud ? defaults.model : storedModel
        let legacyProvider = legacyValues.flatMap { try? $0.decodeIfPresent(AnalysisProvider.self, forKey: .analysisProvider) } ?? nil
        mode = values.value(.mode, or: storedModel.isCloud || legacyProvider == .superwhisper ? .superwhisper : defaults.mode)
        source = values.value(.source, or: defaults.source)
        retentionDays = values.value(.retentionDays, or: defaults.retentionDays)
        launchAtLogin = values.value(.launchAtLogin, or: defaults.launchAtLogin)
        appearance = values.value(.appearance, or: defaults.appearance)
        let legacy = legacyValues.flatMap { try? $0.decodeIfPresent(String.self, forKey: .language) } ?? nil
        languages = (try? values.decodeIfPresent([String].self, forKey: .languages)) ?? legacy.flatMap { ASRModel.best.languages.contains($0) ? [$0] : nil } ?? []
        vocabulary = values.value(.vocabulary, or: defaults.vocabulary)
        replacements = values.value(.replacements, or: defaults.replacements)
        openRouterModel = values.value(.openRouterModel, or: defaults.openRouterModel)
        superwhisperModel = values.value(.superwhisperModel, or: defaults.superwhisperModel)
        superwhisperModelName = values.value(.superwhisperModelName, or: defaults.superwhisperModelName)
        cloudConnected = values.value(.cloudConnected, or: defaults.cloudConnected)
        templates = (try? values.decodeIfPresent([AnalysisTemplate].self, forKey: .templates)).flatMap { $0.isEmpty ? nil : $0 } ?? defaults.templates
        templateID = try? values.decodeIfPresent(UUID.self, forKey: .templateID)
        liveTranscription = values.value(.liveTranscription, or: defaults.liveTranscription)
        globalShortcut = values.value(.globalShortcut, or: defaults.globalShortcut)
        notifyWhenReady = values.value(.notifyWhenReady, or: defaults.notifyWhenReady)
        analyzeAfterTranscription = values.value(.analyzeAfterTranscription, or: defaults.analyzeAfterTranscription)
        microphone = try? values.decodeIfPresent(String.self, forKey: .microphone)
        microphoneChannel = try? values.decodeIfPresent(Int.self, forKey: .microphoneChannel)
        checkForUpdates = values.value(.checkForUpdates, or: defaults.checkForUpdates)
        setupDone = values.value(.setupDone, or: defaults.setupDone)
        fallbackToLocal = values.value(.fallbackToLocal, or: defaults.fallbackToLocal)
        identifyVoices = values.value(.identifyVoices, or: defaults.identifyVoices)
        detectCalls = values.value(.detectCalls, or: defaults.detectCalls)
        stopWhenCallEnds = values.value(.stopWhenCallEnds, or: defaults.stopWhenCallEnds)
        slackNames = values.value(.slackNames, or: defaults.slackNames)
        useCalendar = values.value(.useCalendar, or: defaults.useCalendar)
        hideFromScreenSharing = values.value(.hideFromScreenSharing, or: defaults.hideFromScreenSharing)
        suggestFixes = values.value(.suggestFixes, or: defaults.suggestFixes)
        exportFolder = try? values.decodeIfPresent(String.self, forKey: .exportFolder)
        folders = values.value(.folders, or: defaults.folders)
        askProvider = values.value(.askProvider, or: defaults.askProvider)
        askModel = values.value(.askModel, or: defaults.askModel)
    }
}

extension KeyedDecodingContainer {
    /// A stored value, or `fallback` when it is missing or unreadable, so older and newer files always open.
    func value<T: Decodable>(_ key: Key, or fallback: T) -> T {
        ((try? decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
    }
}

extension String {
    /// Text folded for search: case, accents, Arabic diacritics, hamza seats, tatweel, taa marbuta and alif maqsura
    /// are ignored, so "أحمد" finds "احمد" and "resume" finds "résumé".
    var searchFolded: String {
        var folded = folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        for (variant, plain) in [("أ", "ا"), ("إ", "ا"), ("آ", "ا"), ("ٱ", "ا"), ("ة", "ه"), ("ى", "ي"), ("ـ", "")] {
            folded = folded.replacingOccurrences(of: variant, with: plain)
        }
        return folded
    }
}
