import SwiftUI

/// Questions across meetings, answered by the user's own model, with every claim linked to the line it came from.
struct AskView: View {
    @ObservedObject var state: AppState
    @ObservedObject var session: AskSession
    var folder: String?
    @State private var draft = ""
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var provider: AskProvider { state.preferences.askProvider }
    var model: String {
        let chosen = state.preferences.askModel.trimmingCharacters(in: .whitespaces)
        return chosen.isEmpty ? provider.defaultModel : chosen
    }
    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Group {
                if session.turns.isEmpty { empty } else { conversation }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            composer
        }
        .background(Theme.paper)
        .onAppear { focused = true; normalizeScope() }
        .onChange(of: folder) { _, _ in normalizeScope() }
    }
    var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "text.magnifyingglass").font(.system(size: 18, weight: .medium)).foregroundStyle(Theme.orange)
                Text("Ask your meetings").font(.system(size: 24, weight: .semibold)).tracking(-0.5)
                Spacer()
                if !session.turns.isEmpty {
                    Button { withAnimation(reduceMotion ? nil : Theme.selection) { session.clear() }; focused = true } label: { Label("New Chat", systemImage: "square.and.pencil") }
                        .buttonStyle(ControlStyle(compact: true)).help("Start a new conversation")
                }
            }
            HStack(spacing: 10) {
                Segmented(options: scopes, selection: $session.scope)
                Spacer()
                Button { state.showSettings(.ask) } label: {
                    MonoLabel("\(provider.title)\(model.isEmpty ? "" : " · \(model)")")
                }
                .buttonStyle(PressStyle()).help("Answered with your own \(provider.title). Change in Settings → Ask.")
            }
        }
        .padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 16)
    }
    var scopes: [(AskSession.Scope, String)] {
        var options: [(AskSession.Scope, String)] = [(.all, "All meetings")]
        if let folder { options.append((.folder(folder), folder)) }
        if let id = state.selectedID { options.append((.meeting(id), "Selected meeting")) }
        return options
    }
    func normalizeScope() {
        if !scopes.contains(where: { $0.0 == session.scope }) { session.scope = .all }
    }
    var suggestions: [String] {
        var list = ["What did we decide this week?", "What are my open action items?"]
        let mine = Set(([state.me?.name] + (state.me?.aliases ?? [])).compactMap { $0?.components(separatedBy: " ").first?.lowercased() })
        if let colleague = state.colleagues.first(where: { !mine.contains($0.name.components(separatedBy: " ").first?.lowercased() ?? "") }) { list.append("What did \(colleague.name.components(separatedBy: " ").first ?? colleague.name) ask me to do?") }
        else { list.append("Which topics keep coming up?") }
        return list
    }
    var empty: some View {
        VStack(spacing: 14) {
            Image(systemName: "bubble.left.and.text.bubble.right").font(.system(size: 26, weight: .light)).foregroundStyle(Theme.orange)
            Text("Ask anything about your meetings").font(.system(size: 18, weight: .semibold))
            Text("Answers come from your transcripts and notes, with a link to every line they quote.")
                .font(.system(size: 13)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
            VStack(spacing: 6) {
                ForEach(suggestions, id: \.self) { suggestion in
                    Button { send(suggestion) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.turn.down.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.orange)
                            Text(suggestion).font(.system(size: 12.5))
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12).frame(height: 32)
                    }
                    .buttonStyle(RowStyle())
                }
            }
            .frame(width: 340).padding(.top, 4)
        }
        .padding(24)
    }
    var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28) {
                    ForEach(session.turns) { turn in
                        TurnView(state: state, turn: turn, live: session.answering && turn.id == session.turns.last?.id)
                            .id(turn.id)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 24).padding(.vertical, 24)
                .frame(maxWidth: Theme.readingWidth + 48, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .thinScrollbars()
            }
            .onChange(of: session.turns.last?.answer.count) { _, _ in
                withAnimation(reduceMotion ? nil : Theme.feedback) { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
        .animation(reduceMotion ? nil : Theme.selection, value: session.turns.count)
    }
    var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("", text: $draft, prompt: Text("Ask about \(scopeName)…"), axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 13.5)).lineLimit(1...5).focusEffectDisabled()
                .focused($focused)
                .onSubmit { send(draft) }
                .padding(.vertical, 7)
            if session.answering {
                Button { session.stop() } label: { Image(systemName: "stop.fill").font(.system(size: 10, weight: .bold)) }
                    .buttonStyle(ControlStyle(compact: true, square: true)).help("Stop").accessibilityLabel("Stop answering")
            } else {
                Button { send(draft) } label: { Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold)) }
                    .buttonStyle(ControlStyle(kind: .primary, compact: true, square: true))
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Ask (Return)").accessibilityLabel("Ask")
            }
        }
        .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 4)
        .field(focused: focused)
        .padding(.horizontal, 24).padding(.vertical, 16)
        .animation(reduceMotion ? nil : Theme.feedback, value: focused)
    }
    var scopeName: String {
        switch session.scope {
        case .all: return "all your meetings"
        case .folder(let name): return name
        case .meeting: return "this meeting"
        }
    }
    func send(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !session.answering else { return }
        session.ask(text, meetings: state.meetings, provider: provider, model: model, key: state.readAskKey)
        draft = ""
    }
}

/// One question and its answer: streamed text, linked citations, the meetings it drew on, or what went wrong.
private struct TurnView: View {
    @ObservedObject var state: AppState
    let turn: AskSession.Turn
    let live: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                SpeakerAvatar(source: "microphone", size: 22, initials: state.me.map(\.initials))
                Text(turn.question).font(.system(size: 15, weight: .semibold)).tracking(-0.2).textSelection(.enabled)
            }
            VStack(alignment: .leading, spacing: 12) {
                if turn.answer.isEmpty && turn.failure == nil {
                    HStack(spacing: 8) {
                        DotProgress(value: nil, dots: 12).frame(width: 60, height: 5)
                        Text(turn.sources.isEmpty ? "Reading your meetings…" : "Asking \(state.preferences.askProvider.title)…").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    }
                    .transition(.opacity)
                }
                if !turn.answer.isEmpty {
                    AskAnswer(text: turn.answer, sources: turn.sources) { source, seconds in state.open(source.meetingID, at: seconds) }
                }
                if let failure = turn.failure {
                    InlineHint(symbol: "exclamationmark.circle.fill", text: failure, action: failure.contains("Settings") ? ("Open Settings", { state.showSettings(.ask) }) : nil)
                        .frame(maxWidth: 480, alignment: .leading)
                }
                if turn.finished && turn.failure == nil && !cited.isEmpty { sources }
            }
            .padding(.leading, 32)
        }
    }
    /// Meetings the answer actually cites, in the order they first appear.
    var cited: [AskSource] {
        let tags = AskCitations.parse(turn.answer).map(\.tag)
        return tags.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.compactMap { tag in turn.sources.first { $0.tag == tag } }
    }
    var sources: some View {
        VStack(alignment: .leading, spacing: 4) {
            MonoLabel("Sources")
            ForEach(cited, id: \.tag) { source in
                Button { state.open(source.meetingID, at: nil) } label: {
                    HStack(spacing: 8) {
                        Text(source.tag).font(.system(size: 10.5, weight: .semibold, design: .monospaced)).foregroundStyle(Theme.orangeText)
                            .padding(.horizontal, 5).frame(height: 18).background(Theme.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: Theme.chipRadius, style: .continuous))
                        Text(source.title).font(.system(size: 12.5)).lineLimit(1)
                        Text(source.date.formatted(.dateTime.day().month(.abbreviated))).font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 6).frame(height: 28)
                }
                .buttonStyle(RowStyle())
            }
        }
        .padding(.top, 4)
    }
}

/// An answer in the notes' Markdown subset, with "[M1 12:34]" turned into links that open the meeting at that line.
struct AskAnswer: View {
    let text: String
    let sources: [AskSource]
    let open: (AskSource, Double?) -> Void
    var body: some View {
        MarkdownNotes(text: Self.linked(text, sources: sources)).equatable()
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "ultra-ask", let tag = url.host(), let source = sources.first(where: { $0.tag == tag }) else { return .systemAction }
                open(source, Double(url.lastPathComponent))
                return .handled
            })
    }
    /// Each citation bracket becomes Markdown links, one per time, so the existing renderer shows them as links.
    static func linked(_ text: String, sources: [AskSource]) -> String {
        let citations = AskCitations.parse(text)
        var output = text
        let brackets = Dictionary(grouping: citations, by: \.range).sorted { $0.key.lowerBound > $1.key.lowerBound }
        for (range, items) in brackets {
            var previous: String?
            let links = items.map { item -> String in
                let time = item.seconds.map { Meeting.timestamp($0) }
                let label = previous == item.tag ? (time ?? item.tag) : [item.tag, time].compactMap { $0 }.joined(separator: " ")
                previous = item.tag
                return "[\(label)](ultra-ask://\(item.tag)/\(Int(item.seconds ?? 0)))"
            }
            output.replaceSubrange(range, with: links.joined(separator: ", "))
        }
        return output
    }
}
