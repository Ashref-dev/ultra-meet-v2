import XCTest
@testable import UltraTranscribe

final class AskTests: XCTestCase {
    private func meeting(_ title: String, lines: [String], every step: Double = 20, daysAgo: Double = 0) -> Meeting {
        var meeting = Meeting(title: title)
        meeting.createdAt = Date(timeIntervalSince1970: 1_800_000_000 - daysAgo * 86400)
        meeting.status = .ready
        meeting.segments = lines.enumerated().map { index, text in
            TranscriptSegment(start: Double(index) * step, end: Double(index) * step + step - 1, text: text, source: index.isMultiple(of: 2) ? "microphone" : "system")
        }
        return meeting
    }
    private func filler(_ title: String, count: Int = 40, daysAgo: Double = 0) -> Meeting {
        meeting(title, lines: (0..<count).map { "We talked about the weekly agenda and the office plants, item \($0)." }, daysAgo: daysAgo)
    }

    func testRankingPrefersTheMeetingThatMentionsTheTermEvenInArabicSpellings() {
        var lines = (0..<40).map { "We reviewed the onboarding checklist, step \($0)." }
        lines[24] = "The Kubernetes migration is blocked on the database backup."
        lines[31] = "سنرسل الأسعار الجديدة إلى أحمد يوم الخميس"
        let target = meeting("Infra sync", lines: lines, daysAgo: 5)
        let index = AskIndex(meetings: [filler("Standup", daysAgo: 1), target, filler("Retro", daysAgo: 2)])

        let english = index.context(question: "What blocks the kubernetes migration?", scope: nil, budget: 3000)
        XCTAssertEqual(english.sources.first?.meetingID, target.id)
        XCTAssertTrue(english.text.contains("[08:00] You: The Kubernetes migration is blocked"))

        // No hamza in the question, hamza in the transcript.
        let arabic = index.context(question: "متى نرسل الاسعار الى احمد؟", scope: nil, budget: 3000)
        XCTAssertEqual(arabic.sources.first?.meetingID, target.id)
        XCTAssertTrue(arabic.text.contains("سنرسل الأسعار الجديدة"))
    }

    func testContextStaysWithinBudgetAndLabelsMeetingsInOrder() {
        var meetings = (0..<12).map { filler("Meeting \($0)", count: 120, daysAgo: Double($0)) }
        meetings[3].summary = "## Summary\nThe team agreed to move the launch to March."
        let context = AskIndex(meetings: meetings).context(question: "When is the launch and what about the office plants?", scope: nil, budget: 4000)
        XCTAssertLessThanOrEqual(context.text.count, 4000)
        XCTAssertFalse(context.sources.isEmpty)
        XCTAssertEqual(context.sources.map(\.tag), (1...context.sources.count).map { "M\($0)" })
        XCTAssertEqual(context.sources.first?.meetingID, meetings[3].id)
        XCTAssertTrue(context.text.contains("=== M1: Meeting 3"))
        XCTAssertTrue(context.text.contains("move the launch to March"))
    }

    func testScopeKeepsOnlyChosenMeetings() {
        let first = meeting("Budget", lines: ["The budget is forty thousand."])
        let second = meeting("Hiring", lines: ["We hire two engineers. The budget allows it."])
        let context = AskIndex(meetings: [first, second]).context(question: "budget", scope: [second.id])
        XCTAssertEqual(context.sources.map(\.meetingID), [second.id])
        XCTAssertFalse(context.text.contains("forty thousand"))
    }

    func testOneMeetingThatFitsGoesInWhole() {
        let only = meeting("Design review", lines: (0..<30).map { "Line number \($0) about colors." } + ["The logo stays orange."])
        let context = AskIndex(meetings: [only, filler("Other", count: 400)]).context(question: "logo", scope: [only.id], budget: 60_000)
        XCTAssertEqual(context.sources.map(\.tag), ["M1"])
        XCTAssertTrue(context.text.contains("Transcript:\n[00:00] You: Line number 0 about colors."))
        XCTAssertTrue(context.text.contains("[10:00] You: The logo stays orange."))
    }

    func testCitationsParseEveryFormAndIgnoreOtherBrackets() {
        let text = "Launch moved [M2 12:34]. Owner [M2, 1:02:03]. Twice [M1 00:05, 15:10]. Notes [M3]. Mixed [M1 02:10; M4 04:00]. See [link](x), - [ ] task, [Meeting notes], [M1 soon]."
        let citations = AskCitations.parse(text)
        XCTAssertEqual(citations.map(\.tag), ["M2", "M2", "M1", "M1", "M3", "M1", "M4"])
        XCTAssertEqual(citations.map(\.seconds), [754, 3723, 5, 910, nil, 130, 240])
        XCTAssertEqual(String(text[citations[2].range]), "[M1 00:05, 15:10]")
        XCTAssertEqual(citations[2].range, citations[3].range)
    }

    func testProviderMetadata() {
        XCTAssertEqual(AskProvider.allCases.map(\.rawValue), ["openRouter", "openAI", "anthropic", "codex", "claudeCode"])
        XCTAssertEqual(AskProvider.allCases.map(\.keychainAccount), ["openrouter", "openai", "anthropic", nil, nil])
        XCTAssertEqual(AskProvider.allCases.filter(\.needsKey), [.openRouter, .openAI, .anthropic])
        XCTAssertEqual(AskProvider.codex.defaultModel, "")
        XCTAssertEqual(AskProvider.claudeCode.defaultModel, "sonnet")
        XCTAssertTrue(AskProvider.allCases.allSatisfy { !$0.title.isEmpty && !$0.detail.isEmpty })
    }

    func testRequestsAndErrorsForKeyProviders() throws {
        let messages = [AskMessage(role: .user, text: "Hi")]
        let anthropic = try AskClient.request(provider: .anthropic, model: "claude-sonnet-4-5", system: "Rules", messages: messages, key: "sk-test")
        XCTAssertEqual(anthropic.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(anthropic.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
        let body = try XCTUnwrap(anthropic.httpBody.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertEqual(body["system"] as? String, "Rules")
        XCTAssertEqual(body["stream"] as? Bool, true)
        let openAI = try AskClient.request(provider: .openAI, model: "gpt-5.2", system: "Rules", messages: messages, key: "sk-test")
        XCTAssertEqual(openAI.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test")
        XCTAssertThrowsError(try AskClient.request(provider: .openRouter, model: "x", system: "", messages: messages, key: " "))
        XCTAssertTrue(AskClient.failure(.openAI, status: 401, detail: nil).localizedDescription.contains("Settings → Ask"))
    }

    func testStreamedDeltasFromEveryShape() throws {
        let openAI = ["data: {\"choices\":[{\"delta\":{\"role\":\"assistant\",\"content\":\"\"}}]}", ": OPENROUTER PROCESSING",
                      "data: {\"choices\":[{\"delta\":{\"content\":\"Hel\"}}]}", "data: {\"choices\":[{\"delta\":{\"content\":\"lo\"}}]}", "data: [DONE]"]
        XCTAssertEqual(try openAI.compactMap { try AskClient.delta($0, provider: .openRouter) }.joined(), "Hello")
        let anthropic = ["event: content_block_delta", "data: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"Hi\"}}",
                         "data: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"}}"]
        XCTAssertEqual(try anthropic.compactMap { try AskClient.delta($0, provider: .anthropic) }.joined(), "Hi")
        XCTAssertThrowsError(try AskClient.delta("data: {\"type\":\"error\",\"error\":{\"type\":\"overloaded_error\",\"message\":\"Overloaded\"}}", provider: .anthropic))

        var claude = AskCLIParser(provider: .claudeCode)
        let claudeLines = ["{\"type\":\"system\",\"subtype\":\"init\"}",
                           "{\"type\":\"stream_event\",\"event\":{\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"po\"}}}",
                           "{\"type\":\"stream_event\",\"event\":{\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"ng\"}}}",
                           "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"pong\"}]}}",
                           "{\"type\":\"result\",\"is_error\":false,\"result\":\"pong\"}"]
        XCTAssertEqual(try claudeLines.compactMap { try claude.feed($0) }.joined(), "pong")
        var failing = AskCLIParser(provider: .claudeCode)
        XCTAssertThrowsError(try failing.feed("{\"type\":\"result\",\"is_error\":true,\"result\":\"Not logged in\"}"))

        var codex = AskCLIParser(provider: .codex)
        let codexLines = ["{\"type\":\"thread.started\"}", "{\"type\":\"item.completed\",\"item\":{\"type\":\"agent_message\",\"text\":\"Let me think.\"}}",
                          "{\"type\":\"item.completed\",\"item\":{\"type\":\"agent_message\",\"text\":\"The answer [M1 00:10].\"}}", "{\"type\":\"turn.completed\"}"]
        XCTAssertEqual(try codexLines.compactMap { try codex.feed($0) }, ["The answer [M1 00:10]."])
        XCTAssertNil(codex.finish())
        var codexFailing = AskCLIParser(provider: .codex)
        XCTAssertThrowsError(try codexFailing.feed("{\"type\":\"turn.failed\",\"error\":{\"message\":\"model not supported\"}}"))
    }

    func testCLIArgumentsStayReadOnlyAndPassTheModelOnlyWhenChosen() {
        let codex = AskCLI.arguments(.codex, model: "", system: "Rules")
        XCTAssertFalse(codex.contains("-m"))
        XCTAssertTrue(codex.contains("--ephemeral") && codex.contains("read-only") && codex.contains("shell_tool"))
        XCTAssertEqual(AskCLI.arguments(.codex, model: "gpt-5.5", system: "").suffix(3), ["-m", "gpt-5.5", "-"])
        let claude = AskCLI.arguments(.claudeCode, model: "sonnet", system: "Rules")
        XCTAssertEqual(claude.firstIndex(of: "--tools").map { claude[$0 + 1] }, "")
        XCTAssertEqual(claude.suffix(2), ["--model", "sonnet"])
        XCTAssertTrue(AskCLI.prompt(.codex, system: "Rules", messages: [AskMessage(role: .user, text: "Q")]).hasPrefix("Rules"))
    }

    func testLocatedCLIsAreExecutable() async throws {
        var found = 0
        for provider in [AskProvider.codex, .claudeCode] {
            guard let url = await AskCLI.locate(provider) else { continue }
            found += 1
            XCTAssertTrue(FileManager.default.isExecutableFile(atPath: url.path))
            let version = await AskCLI.version(url)
            XCTAssertNotNil(version)
        }
        if found == 0 { throw XCTSkip("Neither the Codex CLI nor Claude Code is installed.") }
    }

    /// Runs the real CLIs, which use the signed-in plans. ASK_LIVE=1 swift test --filter AskTests
    func testLiveCLIsAnswerWithCitations() async throws {
        guard ProcessInfo.processInfo.environment["ASK_LIVE"] == "1" else { throw XCTSkip("Set ASK_LIVE=1 to run the CLIs.") }
        let notes = meeting("Pricing call", lines: ["Hello everyone.", "We agreed the price is 49 euros per seat.", "Great, thanks."])
        let context = AskIndex(meetings: [notes]).context(question: "What price did we agree?", scope: nil)
        for provider in [AskProvider.claudeCode, .codex] {
            let summary = try await AskClient.check(provider: provider, model: provider.defaultModel, key: nil)
            print("ASK_LIVE check \(provider.rawValue): \(summary)")
            var answer = ""
            let started = Date()
            for try await delta in AskClient.stream(provider: provider, model: provider.defaultModel, system: AskPrompt.system(today: Date()) + "\n\n" + context.text,
                                                    messages: [AskMessage(role: .user, text: "What price did we agree?")], key: nil) {
                answer += delta
            }
            print("ASK_LIVE \(provider.rawValue) in \(Int(Date().timeIntervalSince(started))) s: \(answer)")
            XCTAssertTrue(answer.contains("49"))
            XCTAssertFalse(AskCitations.parse(answer).isEmpty)
        }
    }

    func testMeetingsKeepTheirTagsAcrossAConversation() {
        func meeting(_ title: String, _ text: String) -> Meeting {
            var meeting = Meeting(title: title)
            meeting.segments = [TranscriptSegment(start: 0, end: 5, text: text, source: "system")]
            return meeting
        }
        let pricing = meeting("Pricing", "The price is 49 euros per seat.")
        let hiring = meeting("Hiring", "We hire two engineers in March.")
        let index = AskIndex(meetings: [pricing, hiring])
        let first = index.context(question: "price", scope: nil)
        let followUp = index.context(question: "hire engineers", scope: nil, tags: Dictionary(uniqueKeysWithValues: first.sources.map { ($0.meetingID, $0.tag) }))
        XCTAssertEqual(first.sources.first { $0.meetingID == hiring.id }?.tag, followUp.sources.first { $0.meetingID == hiring.id }?.tag)
        XCTAssertEqual(first.sources.first { $0.meetingID == pricing.id }?.tag, followUp.sources.first { $0.meetingID == pricing.id }?.tag)
        let fresh = index.context(question: "hire", scope: [hiring.id], tags: [pricing.id: "M1"])
        XCTAssertEqual(fresh.sources.map(\.tag), ["M2"], "a new meeting never reuses a tag already given")
    }
}
