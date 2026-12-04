import Foundation
import XCTest

/// Runs the built `ultra` binary against a temporary library; never the real one.
final class CLITests: XCTestCase {
    private var root: URL!
    private let binary = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".build/debug/ultra")

    override func setUpWithError() throws {
        guard FileManager.default.isExecutableFile(atPath: binary.path) else { throw XCTSkip("Build the ultra product first: swift build --product ultra") }
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ultra-cli-\(UUID().uuidString)")
        try write(id: "AAAA1111-0000-0000-0000-000000000001", title: "Older sync", createdAt: 100, segments: [
            ["start": 1, "end": 3, "text": "Hello team", "source": "microphone"],
        ])
        try write(id: "AAAA2222-0000-0000-0000-000000000002", title: "Budget review", createdAt: 5000, extra: ["notes": "Mine", "summary": "AI said", "keepUntil": 20.0], segments: [
            ["start": 2, "end": 5, "text": "مرحبا أحمد", "source": "system", "voice": 2],
            ["start": 10, "end": 12, "text": "Let us start", "source": "microphone"],
            ["start": 20, "end": 22, "text": "Cut line", "source": "system"],
        ])
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func write(id: String, title: String, createdAt: Double, extra: [String: Any] = [:], segments: [[String: Any]]) throws {
        let folder = root.appendingPathComponent("Meetings/\(id)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var object: [String: Any] = ["id": id, "title": title, "createdAt": createdAt, "duration": 30.0, "status": "ready", "futureKey": true]
        object["segments"] = segments.map { $0.merging(["id": UUID().uuidString]) { a, _ in a } }
        object.merge(extra) { _, b in b }
        try JSONSerialization.data(withJSONObject: object).write(to: folder.appendingPathComponent("meeting.json"))
    }

    private func run(_ arguments: String...) throws -> (code: Int32, out: String, err: String) {
        let process = Process()
        process.executableURL = binary
        process.arguments = ["--library", root.path] + arguments
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let output = out.fileHandleForReading.readDataToEndOfFile()
        let error = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: output, as: UTF8.self), String(decoding: error, as: UTF8.self))
    }

    func testListIsNewestFirstAndJSONParses() throws {
        let text = try run("list")
        XCTAssertEqual(text.code, 0)
        let rows = text.out.split(separator: "\n")
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows[0].hasPrefix("aaaa2222"))
        XCTAssertEqual(try run("list", "--limit", "1").out.split(separator: "\n").count, 1)
        let json = try JSONSerialization.jsonObject(with: Data(try run("list", "--json").out.utf8)) as? [[String: Any]]
        XCTAssertEqual(json?.map { $0["title"] as? String }, ["Budget review", "Older sync"])
    }

    func testSearchFoldsArabic() throws {
        let result = try run("search", "احمد")
        XCTAssertEqual(result.code, 0)
        XCTAssertTrue(result.out.contains("Budget review"))
        XCTAssertTrue(result.out.contains("[00:02] Colleague 2: مرحبا أحمد"))
        XCTAssertFalse(result.out.contains("Older sync"))
        XCTAssertEqual(try run("search", "nothinghere").code, 1)
    }

    func testShowMarkdownLayoutHonorsKeepUntil() throws {
        let result = try run("show", "aaaa22")
        XCTAssertEqual(result.code, 0)
        let lines = result.out.components(separatedBy: "\n")
        XCTAssertEqual(lines[0], "# Budget review")
        XCTAssertTrue(lines[2].hasSuffix(" · 00:20"))
        XCTAssertTrue(result.out.contains("\n\n## Meeting notes\n\nAI said\n\n## My notes\n\nMine\n\n## Transcript\n\n[00:02] Colleague 2: مرحبا أحمد\n[00:10] You: Let us start\n"))
        XCTAssertFalse(result.out.contains("Cut line"))
        XCTAssertEqual(try run("transcript", "latest").out, "[00:02] Colleague 2: مرحبا أحمد\n[00:10] You: Let us start\n")
    }

    func testAmbiguousPrefixFails() throws {
        let result = try run("show", "aaaa")
        XCTAssertEqual(result.code, 1)
        XCTAssertTrue(result.err.contains("matches 2 meetings"))
        XCTAssertEqual(try run("show", "ffff").code, 1)
    }

    func testUsageErrors() throws {
        XCTAssertEqual(try run("frobnicate").code, 2)
        XCTAssertEqual(try run("show").code, 2)
        XCTAssertEqual(try run("list", "--limit", "x").code, 2)
        XCTAssertEqual(try run("--help").code, 0)
    }
}
