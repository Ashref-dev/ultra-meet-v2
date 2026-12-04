import AppKit
import ApplicationServices

struct SlackHuddleState: Equatable {
    var participants: [String]
    var speaking: [String]
    var me: String?
}

/// Reads who is in the current Slack huddle and who is talking, from Slack's accessibility tree. Read only: the one
/// attribute ever set is AXManualAccessibility, which asks Electron to expose its web content to assistive apps.
enum SlackHuddle {
    static var trusted: Bool { AXIsProcessTrusted() }

    /// Shows the system Accessibility prompt. Call only from a user action.
    static func requestTrust() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    static func read() -> SlackHuddleState? {
        guard trusted, let slack = NSRunningApplication.runningApplications(withBundleIdentifier: CallApp.slack.bundleID).first else { return nil }
        // A busy Slack must never stall the sampler for the default six seconds per call.
        _ = AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25)
        let app = AXUIElementCreateApplication(slack.processIdentifier)
        _ = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return nil }
        // The main window holds every channel and message; a huddle window is far smaller, so it is read first.
        let huddle = windows.filter { title(of: $0).localizedCaseInsensitiveContains("huddle") }
        var walk = TreeWalk(deadline: Date().addingTimeInterval(0.15))
        walk.run(huddle + windows.filter { !title(of: $0).localizedCaseInsensitiveContains("huddle") })
        return parse(labels: walk.labels)
    }

    /// Turns the labels read from huddle tiles into a state, or nil when no participant is found.
    ///
    /// `labels` holds, for each participant tile in tree order, the tile's DOM facts and texts: `dom#<id>` for a DOM id,
    /// `dom.<class>` for a DOM class, any accessible text as is, then `dom/` where the tile ends. A tile opens at a
    /// `huddle-grid-gridcell-<user>` id (`self_<user>` for the person recording) or a `p-huddle_peer_tile` class.
    /// The person is named by "View <name>'s profile"; the talking mark is the
    /// `p-huddle_peer_tile__overlay--active_speaker` class on the tile or inside it. Those come from Slack's web client
    /// as read on Windows (anomalyco/hex#859); "<name>, speaking" and "<name> is speaking" texts are accepted too.
    static func parse(labels: [String]) -> SlackHuddleState? {
        var participants: [String] = [], speaking: [String] = [], me: String?
        var tile: (name: String?, me: Bool, speaking: Bool)?
        func close() {
            guard let open = tile, let name = open.name else { tile = nil; return }
            if !participants.contains(name) { participants.append(name) }
            if open.speaking, !speaking.contains(name) { speaking.append(name) }
            if open.me { me = name }
            tile = nil
        }
        for label in labels {
            if label == "dom/" { close(); continue }
            if tile == nil {
                if label.hasPrefix("dom#" + gridCell) {
                    tile = (nil, label.dropFirst(4 + gridCell.count).hasPrefix("self_"), false)
                } else if label == "dom." + peerTile {
                    tile = (nil, false, false)
                }
                continue
            }
            if label == "dom." + activeSpeaker { tile?.speaking = true; continue }
            if label.hasPrefix("dom") { continue }
            if let name = profileName(label) {
                if tile?.name == nil { tile?.name = name }
            } else if let (name, talking) = spokenName(label) {
                if tile?.name == nil { tile?.name = name }
                if talking { tile?.speaking = true }
            }
        }
        close()
        return participants.isEmpty ? nil : SlackHuddleState(participants: participants, speaking: speaking, me: me)
    }

    static let gridCell = "huddle-grid-gridcell-"
    static let peerTile = "p-huddle_peer_tile"
    static let activeSpeaker = "p-huddle_peer_tile__overlay--active_speaker"

    /// "View Ana Ruiz's profile" (straight or curly apostrophe) gives "Ana Ruiz".
    private static func profileName(_ label: String) -> String? {
        guard label.hasPrefix("View ") else { return nil }
        for suffix in ["'s profile", "\u{2019}s profile"] where label.hasSuffix(suffix) {
            let name = label.dropFirst(5).dropLast(suffix.count).trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : name
        }
        return nil
    }

    /// "Ana Ruiz, speaking" or "Ana Ruiz is talking" gives the name and the talking mark.
    private static func spokenName(_ label: String) -> (String, Bool)? {
        guard let match = label.firstMatch(of: #/^(.{1,80}?)(?:,\s*|\s+is\s+)(?:speaking|talking)\b/#.ignoresCase()) else { return nil }
        let name = match.1.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : (name, true)
    }

    private static func title(of window: AXUIElement) -> String {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &value) == .success else { return "" }
        return value as? String ?? ""
    }
}

/// Breadth-first over Slack's windows until a huddle tile is found, then that tile's subtree in order, so its name and
/// talking mark stay together. Bounded by element count, depth and time, since Slack's tree can hold tens of thousands
/// of elements.
private struct TreeWalk {
    let deadline: Date
    var budget = 4000
    let maxDepth = 40
    private(set) var labels: [String] = []

    private static let keys = [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute, kAXValueAttribute,
                               "AXDOMIdentifier", "AXDOMClassList", kAXChildrenAttribute] as CFArray

    init(deadline: Date) { self.deadline = deadline }

    private struct Node {
        var texts: [String] = []
        var id = ""
        var classes: [String] = []
        var children: [AXUIElement] = []
        var isTile: Bool { id.hasPrefix(SlackHuddle.gridCell) || classes.contains(SlackHuddle.peerTile) }
    }

    mutating func run(_ windows: [AXUIElement]) {
        var queue = windows.map { ($0, 0) }
        var head = 0
        while head < queue.count, spend() {
            let (element, depth) = queue[head]
            head += 1
            let node = read(element)
            if node.isTile {
                tile(node, depth: depth)
                labels.append("dom/")
            } else if depth < maxDepth {
                queue += node.children.map { ($0, depth + 1) }
            }
        }
    }

    private mutating func tile(_ node: Node, depth: Int) {
        if !node.id.isEmpty { labels.append("dom#" + node.id) }
        labels += node.classes.map { "dom." + $0 }
        labels += node.texts
        guard depth < maxDepth else { return }
        for child in node.children where spend() { tile(read(child), depth: depth + 1) }
    }

    private mutating func spend() -> Bool {
        guard budget > 0, Date() < deadline else { return false }
        budget -= 1
        return true
    }

    private func read(_ element: AXUIElement) -> Node {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, Self.keys, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
              let list = values as? [Any], list.count == 7 else { return Node() }
        var node = Node()
        node.texts = list[0...3].compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        node.id = list[4] as? String ?? ""
        node.classes = list[5] as? [String] ?? []
        node.children = list[6] as? [AXUIElement] ?? []
        return node
    }
}

/// Samples the huddle once a second while a recording runs, and names lines of the other side from it afterwards.
final class SlackHuddleSampler: @unchecked Sendable {
    /// A reading stands until the next one, but never longer than this, so a stalled read never keeps naming someone.
    static let hold: Double = 2

    private let read: @Sendable () -> SlackHuddleState?
    private let trusted: @Sendable () -> Bool
    private let queue = DispatchQueue(label: "tn.achraf.ultratranscribe.huddle", qos: .utility)
    // Guards everything below: the timer writes on `queue`, callers read from any thread.
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?
    private var samples: [(seconds: Double, speaking: [String])] = []
    private var people: [String] = []
    private var seenMe: [String] = []

    init(read: @escaping @Sendable () -> SlackHuddleState? = { SlackHuddle.read() },
         trusted: @escaping @Sendable () -> Bool = { SlackHuddle.trusted }) {
        self.read = read
        self.trusted = trusted
    }

    var timeline: [(seconds: Double, speaking: [String])] { lock.withLock { samples } }
    var participants: [String] { lock.withLock { people } }

    /// Starts sampling. `elapsed` is the recording's own clock, so pauses do not shift the timeline. Does nothing
    /// without Accessibility permission.
    /// `elapsed` is the recording's time, or nil while it is paused, when nothing is sampled.
    func start(elapsed: @escaping @Sendable () -> Double?) {
        guard trusted() else { return }
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now(), repeating: 1, leeway: .milliseconds(100))
        source.setEventHandler { [weak self] in
            guard let self, self.trusted() else { return }
            guard let seconds = elapsed() else { return }
            self.record(self.read(), at: seconds)
        }
        lock.withLock {
            timer?.cancel()
            timer = source
        }
        source.resume()
    }

    func stop() {
        lock.withLock {
            timer?.cancel()
            timer = nil
        }
    }

    /// A failed read records nobody talking, which ends the previous reading's hold.
    func record(_ state: SlackHuddleState?, at seconds: Double) {
        lock.withLock {
            samples.append((seconds, state?.speaking ?? []))
            for name in state?.participants ?? [] where !people.contains(name) { people.append(name) }
            if let me = state?.me, !seenMe.contains(me) { seenMe.append(me) }
        }
    }

    /// A name for a line of the other side spoken over `start`...`end`, never a guess: one person other than me marked
    /// talking for more than half of it, or the only other person in the huddle.
    func name(for start: Double, end: Double, excluding me: [String]) -> String? {
        let (samples, people, seenMe) = lock.withLock { (self.samples, self.people, self.seenMe) }
        let mine = Set((me + seenMe).map(Self.key))
        let others = people.filter { !mine.contains(Self.key($0)) }
        if end > start {
            var time: [String: Double] = [:]
            for (index, sample) in samples.enumerated() {
                let until = min(index + 1 < samples.count ? samples[index + 1].seconds : .infinity, sample.seconds + Self.hold)
                let overlap = min(until, end) - max(sample.seconds, start)
                let talking = Set(sample.speaking.filter { !mine.contains(Self.key($0)) })
                guard overlap > 0, talking.count == 1, let name = talking.first else { continue }
                time[name, default: 0] += overlap
            }
            if let best = time.max(by: { $0.value < $1.value }), best.value > (end - start) / 2 { return best.key }
        }
        return others.count == 1 ? others[0] : nil
    }

    private static func key(_ name: String) -> String {
        name.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespaces).lowercased()
    }
}
