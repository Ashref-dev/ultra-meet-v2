import AppKit
import XCTest
@testable import UltraTranscribe

final class ExportTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ExportTests-\(UUID().uuidString)")

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func meeting(title: String = "Weekly sync") -> Meeting {
        var meeting = Meeting(title: title, createdAt: Date(timeIntervalSince1970: 1_780_000_000))
        meeting.duration = 125
        meeting.status = .ready
        meeting.summary = "## Decisions\n- Ship **Friday**\n- [ ] Write the *release* notes"
        meeting.segments = [
            .init(start: 3725.5, end: 3730.25, text: "Second line", source: "system", language: "English"),
            .init(start: 1.2, end: 0.5, text: "First\nline", source: "microphone", language: "English"),
            .init(start: 10, end: 12, text: "Third", source: "microphone", language: "English")
        ]
        return meeting
    }

    func testFrontmatterQuotesTitleAndListsSpeakers() {
        let markdown = MeetingExport.markdown(meeting(title: #"Q3: the "big" plan"#), frontmatter: true)
        XCTAssertTrue(markdown.hasPrefix("---\n"))
        XCTAssertTrue(markdown.contains(#"title: "Q3: the \"big\" plan""#))
        XCTAssertTrue(markdown.contains(#"duration: "02:05""#))
        XCTAssertTrue(markdown.contains(#"speakers: ["Colleagues", "You"]"#))
        XCTAssertTrue(markdown.contains("tags: [meeting]\n---\n\n# Q3:"))
        XCTAssertFalse(MeetingExport.markdown(meeting(), frontmatter: false).hasPrefix("---"))
    }

    func testSubtitlesAreOrderedAndTimed() {
        let srt = MeetingExport.srt(meeting())
        XCTAssertEqual(srt, """
        1
        00:00:01,200 --> 00:00:01,200
        You: First line

        2
        00:00:10,000 --> 00:00:12,000
        You: Third

        3
        01:02:05,500 --> 01:02:10,250
        Colleagues: Second line

        """)
    }

    func testFileNameDropsReservedCharactersAndCapsBytes() {
        let name = MeetingExport.fileName(meeting(title: #"Plan: a/b \ c*?"<>|#^[x]"#), format: .markdown)
        XCTAssertTrue(name.hasSuffix(" Plan a b c x.md"), name)
        XCTAssertNotNil(name.range(of: #"^\d{4}-\d{2}-\d{2} "#, options: .regularExpression))
        let arabic = MeetingExport.fileName(meeting(title: String(repeating: "اجتماع الفريق الأسبوعي ", count: 10)), format: .word)
        XCTAssertLessThanOrEqual(arabic.utf8.count, 120)
        XCTAssertTrue(arabic.hasSuffix(".docx"))
        XCTAssertFalse(arabic.contains("\u{FFFD}"))
        XCTAssertEqual(MeetingExport.fileName(meeting(title: "///"), format: .text).count, "2026-05-28.txt".count)
    }

    func testHTMLCoversTheSubsetAndEscapes() {
        let html = MarkdownHTML.html("""
        # One
        ## Two
        ### Three
        - item with `a<b`
        - [ ] open
        - [x] done
        **bold** and *italic* and [site](https://example.com) and [bad](javascript:alert(1))
        <script>alert("x")</script>
        """)
        for fragment in ["<h1>One</h1>", "<h2>Two</h2>", "<h3>Three</h3>", "<ul>", "<li>item with <code>a&lt;b</code></li>",
                         "\u{2610} open", "\u{2611} done", "<strong>bold</strong>", "<em>italic</em>",
                         "<a href=\"https://example.com\">site</a>", "&lt;script&gt;", "<meta charset=\"utf-8\">"] {
            XCTAssertTrue(html.contains(fragment), fragment)
        }
        XCTAssertFalse(html.contains("<script>"))
        XCTAssertFalse(html.contains("javascript:"))
        XCTAssertTrue(MarkdownHTML.html("5 * 3 * 2").contains("5 * 3 * 2"))
    }

    @MainActor func testWordDocumentIsAZipThatReadsBack() throws {
        let data = try MeetingExport.data(meeting(title: "Budget review"), format: .word)
        XCTAssertTrue(data.starts(with: Data("PK".utf8)))
        let text = try NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil)
        XCTAssertTrue(text.string.contains("Budget review"))
        XCTAssertTrue(text.string.contains("Ship Friday"))
    }

    func testFolderExportKeepsUserEditsAndRewritesUnchangedFiles() throws {
        var current = meeting()
        let first = try XCTUnwrap(FolderExport.write(current, to: folder, previousHash: nil))
        XCTAssertEqual(first.url.lastPathComponent, MeetingExport.fileName(current, format: .markdown))

        current.notes = "Added later"
        let second = try XCTUnwrap(FolderExport.write(current, to: folder, previousHash: first.hash))
        XCTAssertEqual(second.url, first.url)
        XCTAssertTrue(try String(contentsOf: second.url, encoding: .utf8).contains("Added later"))

        try "Edited in Obsidian".write(to: second.url, atomically: true, encoding: .utf8)
        current.notes = "Changed again"
        XCTAssertNil(try FolderExport.write(current, to: folder, previousHash: second.hash))
        XCTAssertEqual(try String(contentsOf: second.url, encoding: .utf8), "Edited in Obsidian")

        let fresh = try XCTUnwrap(FolderExport.write(current, to: folder, previousHash: nil))
        XCTAssertTrue(fresh.url.lastPathComponent.hasSuffix(" 2.md"), fresh.url.lastPathComponent)
        XCTAssertEqual(try String(contentsOf: second.url, encoding: .utf8), "Edited in Obsidian")
    }

    func testANumberedExportKeepsBeingUpdated() throws {
        var current = meeting()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "Someone else's note".write(to: folder.appendingPathComponent(MeetingExport.fileName(current, format: .markdown)), atomically: true, encoding: .utf8)
        let first = try XCTUnwrap(FolderExport.write(current, to: folder, previousHash: nil))
        XCTAssertTrue(first.url.lastPathComponent.hasSuffix(" 2.md"))
        current.notes = "Added later"
        let second = try XCTUnwrap(FolderExport.write(current, to: folder, previousHash: first.hash, previousFile: first.url.lastPathComponent))
        XCTAssertEqual(second.url, first.url)
        XCTAssertTrue(try String(contentsOf: second.url, encoding: .utf8).contains("Added later"))
        current.title = "Renamed meeting"
        let renamed = try XCTUnwrap(FolderExport.write(current, to: folder, previousHash: second.hash, previousFile: second.url.lastPathComponent))
        XCTAssertTrue(renamed.url.lastPathComponent.contains("Renamed meeting"))
    }

    func testPlainTextHasNoMarkdownSyntax() {
        let text = MeetingExport.text(meeting())
        XCTAssertFalse(text.components(separatedBy: "\n").contains { $0.hasPrefix("#") })
        XCTAssertFalse(text.contains("**"))
        XCTAssertTrue(text.contains("\u{2022} Ship Friday"))
        XCTAssertTrue(text.contains("\u{2610} Write the release notes"))
        XCTAssertTrue(text.contains("[00:01] You: First"))
    }
}
