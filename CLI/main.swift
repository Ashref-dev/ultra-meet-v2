import AppKit
import Foundation

let bundleID = "tn.achraf.ultratranscribe"
let commandNotification = Notification.Name("tn.achraf.ultratranscribe.command")

struct Failure: Error {
    let message: String
    let code: Int32
    static func usage(_ message: String) -> Failure { Failure(message: message + " Run \"ultra help\" for usage.", code: 2) }
    static func failed(_ message: String) -> Failure { Failure(message: message, code: 1) }
}

let usage = """
Usage: ultra [--library <path>] <command> [options]

Commands:
  list [--limit N] [--json]                       Meetings, newest first
  search <words...> [--json]                      Meetings whose title, notes or transcript contain the words
  show <id|latest> [--transcript|--notes|--ai] [--json]
                                                  A meeting as Markdown, or one part of it
  transcript <id|latest>                          The transcript
  notes <id|latest>                               Your notes
  status                                          Whether the app runs and a meeting is recording
  start | stop | toggle                           Control recording in the running app
  help, --help                                    This help
  --version                                       The version

<id> is any unique start of a meeting id, as shown by "ultra list".
"""

/// The app's version when this binary sits in <app>/Contents/MacOS, else "development".
var version: String {
    let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let plist = executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
    guard let info = NSDictionary(contentsOf: plist), let value = info["CFBundleShortVersionString"] as? String else { return "development" }
    return value
}

struct Arguments {
    var positional: [String] = []
    var flags: Set<String> = []
    var limit: Int?
    var library: URL?

    static let knownFlags: Set<String> = ["--json", "--transcript", "--notes", "--ai", "--help", "--version"]

    init(_ raw: [String]) throws {
        var rest = raw[...]
        while let argument = rest.popFirst() {
            switch argument {
            case "--limit":
                guard let value = rest.popFirst(), let number = Int(value), number > 0 else { throw Failure.usage("--limit needs a positive number.") }
                limit = number
            case "--library":
                guard let value = rest.popFirst() else { throw Failure.usage("--library needs a path.") }
                library = URL(fileURLWithPath: (value as NSString).expandingTildeInPath, isDirectory: true)
            case "-h": flags.insert("--help")
            case _ where argument.hasPrefix("--"):
                guard Self.knownFlags.contains(argument) else { throw Failure.usage("Unknown option \(argument).") }
                flags.insert(argument)
            default: positional.append(argument)
            }
        }
    }
    var json: Bool { flags.contains("--json") }
}

func singleKey(_ arguments: Arguments, _ command: String) throws -> String {
    guard arguments.positional.count == 2 else { throw Failure.usage("\(command) needs one meeting id or \"latest\".") }
    return arguments.positional[1]
}

func lookup(_ library: Library, _ key: String) throws -> Record {
    do { return try library.find(key) } catch let error as LookupError { throw Failure.failed(error.message) }
}

func search(_ library: Library, words: [String], json: Bool) -> Int32 {
    let terms = words.map(\.searchFolded)
    let hits: [(Record, Line?)] = library.meetings().compactMap { meeting in
        let kept = meeting.kept
        let haystack = ([meeting.title, meeting.notes, meeting.summary] + kept.map(\.text)).joined(separator: "\n").searchFolded
        guard terms.allSatisfy(haystack.contains) else { return nil }
        let line = kept.first { line in let text = line.text.searchFolded; return terms.contains(where: text.contains) }
        return (meeting, line)
    }
    if json {
        print(Format.json(hits.map { meeting, line -> [String: Any] in
            var object = Format.summaryJSON(meeting)
            if let line { object["match"] = ["start": line.start, "speaker": line.speaker, "text": line.text] }
            return object
        }))
    } else {
        for (meeting, line) in hits {
            print(Format.listRow(meeting))
            if let line { print("    " + Format.line(line)) }
        }
    }
    if hits.isEmpty && !json { FileHandle.standardError.write(Data("No meeting contains \"\(words.joined(separator: " "))\".\n".utf8)) }
    return hits.isEmpty ? 1 : 0
}

func send(_ command: String) throws {
    guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else {
        throw Failure.failed("Ultra Transcribe is not running; open it first.")
    }
    DistributedNotificationCenter.default().postNotificationName(commandNotification, object: nil, userInfo: ["command": command], deliverImmediately: true)
    print("Sent \(command) to Ultra Transcribe.")
}

func run(_ raw: [String]) throws -> Int32 {
    let arguments = try Arguments(raw)
    if arguments.flags.contains("--version") { print("ultra \(version)"); return 0 }
    guard let command = arguments.positional.first, !arguments.flags.contains("--help"), command != "help" else { print(usage); return 0 }
    let library = Library(root: arguments.library ?? Library.defaultRoot)

    switch command {
    case "list":
        let meetings = Array(library.meetings().prefix(arguments.limit ?? .max))
        if arguments.json { print(Format.json(meetings.map(Format.summaryJSON))) } else { meetings.map(Format.listRow).forEach { print($0) } }
    case "search":
        guard arguments.positional.count > 1 else { throw Failure.usage("search needs at least one word.") }
        return search(library, words: Array(arguments.positional.dropFirst()), json: arguments.json)
    case "show":
        let meeting = try lookup(library, try singleKey(arguments, command))
        let parts = arguments.flags.intersection(["--transcript", "--notes", "--ai"])
        guard parts.count <= 1 else { throw Failure.usage("Choose one of --transcript, --notes or --ai.") }
        if arguments.json { print(Format.json(Format.fullJSON(meeting))); return 0 }
        switch parts.first {
        case "--transcript": print(Format.transcript(meeting))
        case "--notes": print(meeting.notes)
        case "--ai": print(meeting.summary)
        default: print(Format.markdown(meeting), terminator: "")
        }
    case "transcript": print(Format.transcript(try lookup(library, try singleKey(arguments, command))))
    case "notes": print(try lookup(library, try singleKey(arguments, command)).notes)
    case "status":
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
        let recording = library.meetings().first { $0.status == "recording" }
        print("App: \(running ? "running" : "not running")")
        print("Recording: " + (recording.map { "yes, \($0.title) (\($0.shortID))" } ?? "no"))
    case "start", "stop", "toggle":
        guard arguments.positional.count == 1 else { throw Failure.usage("\(command) takes no arguments.") }
        try send(command)
    default:
        throw Failure.usage("Unknown command \"\(command)\".")
    }
    return 0
}

do {
    exit(try run(Array(CommandLine.arguments.dropFirst())))
} catch let failure as Failure {
    FileHandle.standardError.write(Data((failure.message + "\n").utf8))
    exit(failure.code)
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(1)
}
