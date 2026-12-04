import Foundation

/// One conversation with Ask while the library is open: questions, streamed answers and the meetings they cite.
@MainActor
final class AskSession: ObservableObject {
    struct Turn: Identifiable, Equatable {
        let id = UUID()
        let question: String
        var answer = ""
        var sources: [AskSource] = []
        var failure: String?
        var finished = false
    }
    enum Scope: Hashable { case all, folder(String), meeting(UUID) }
    @Published private(set) var turns: [Turn] = []
    @Published var scope = Scope.all
    @Published private(set) var answering = false
    private var task: Task<Void, Never>?
    /// Each meeting keeps the tag it first got in this conversation, so earlier answers' citations stay right.
    private var tags: [UUID: String] = [:]

    func ask(_ question: String, meetings: [Meeting], provider: AskProvider, model: String, key: @escaping (AskProvider) -> String?) {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !answering else { return }
        let history = turns.filter { $0.finished && $0.failure == nil }.suffix(4)
        turns.append(Turn(question: question))
        answering = true
        let scoped: Set<UUID>? = switch scope {
        case .all: nil
        case .folder(let name): Set(meetings.filter { $0.folder == name }.map(\.id))
        case .meeting(let id): [id]
        }
        let ready = meetings.filter { !$0.keptSegments.isEmpty || !$0.summary.isEmpty }
        let retrieval = (history.map(\.question) + [question]).joined(separator: " ")
        let known = tags
        task = Task { [weak self] in
            defer { self?.answering = false; self?.task = nil }
            let context = await Task.detached(priority: .userInitiated) { AskIndex(meetings: ready).context(question: retrieval, scope: scoped, tags: known) }.value
            guard let self, !Task.isCancelled else { return }
            for source in context.sources { self.tags[source.meetingID] = source.tag }
            self.update { $0.sources = context.sources }
            guard !context.sources.isEmpty else {
                self.update { $0.failure = "There are no transcribed meetings in this scope yet."; $0.finished = true }
                return
            }
            let system = AskPrompt.system(today: Date()) + "\n\nMeetings:\n\n" + context.text
            let messages = history.flatMap { [AskMessage(role: .user, text: $0.question), AskMessage(role: .assistant, text: $0.answer)] } + [AskMessage(role: .user, text: question)]
            do {
                for try await delta in AskClient.stream(provider: provider, model: model, system: system, messages: messages, key: key(provider)) {
                    self.update { $0.answer += delta }
                }
                self.update { $0.finished = true }
            } catch is CancellationError {
                self.update { $0.finished = true }
            } catch {
                self.update { $0.failure = error.localizedDescription; $0.finished = true }
            }
        }
    }
    func stop() { task?.cancel() }
    func clear() {
        task?.cancel()
        turns = []
        tags = [:]
    }
    private func update(_ change: (inout Turn) -> Void) {
        guard !turns.isEmpty else { return }
        change(&turns[turns.count - 1])
    }
}
