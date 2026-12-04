import AppKit
import CoreAudio

/// A call app, named the way people know it. Several bundle ids can share a name (the two Teams builds).
struct CallApp: Hashable, Sendable {
    let name: String
    let bundleID: String

    static let slack = CallApp(name: "Slack", bundleID: "com.tinyspeck.slackmacgap")
    static let safari = CallApp(name: "Safari", bundleID: "com.apple.Safari")
    static let known: [CallApp] = [
        slack,
        CallApp(name: "Zoom", bundleID: "us.zoom.xos"),
        CallApp(name: "Microsoft Teams", bundleID: "com.microsoft.teams2"),
        CallApp(name: "Microsoft Teams", bundleID: "com.microsoft.teams"),
        CallApp(name: "FaceTime", bundleID: "com.apple.FaceTime"),
        CallApp(name: "Webex", bundleID: "Cisco-Systems.Spark"),
        CallApp(name: "Discord", bundleID: "com.hnc.Discord"),
        CallApp(name: "Google Chrome", bundleID: "com.google.Chrome"),
        CallApp(name: "Arc", bundleID: "company.thebrowser.Browser"),
        CallApp(name: "Dia", bundleID: "company.thebrowser.dia"),
        safari,
        CallApp(name: "Microsoft Edge", bundleID: "com.microsoft.edgemac"),
        CallApp(name: "Brave", bundleID: "com.brave.Browser"),
        CallApp(name: "Firefox", bundleID: "org.mozilla.firefox")
    ]

    /// The call app an audio process belongs to. Call apps play and record from helper processes
    /// ("com.tinyspeck.slackmacgap.helper", "com.google.Chrome.helper"), so a bundle id counts when it is the app's id or
    /// starts with it followed by a dot; the dot keeps "com.microsoft.teams2" from matching the older Teams.
    /// Safari's audio runs in WebKit's shared GPU process, which Mail and other apps use too, so it is Safari's only while
    /// Safari is open.
    static func owner(of bundleID: String, safariRunning: Bool) -> CallApp? {
        if bundleID.hasPrefix("com.apple.WebKit") { return safariRunning ? safari : nil }
        return known.first { bundleID == $0.bundleID || bundleID.hasPrefix($0.bundleID + ".") }
    }
}

struct CallActivity: Equatable, Sendable {
    var input: Bool
    var output: Bool
}

/// Which call apps are using the microphone or playing sound right now, from Core Audio's process list (macOS 14.2+).
/// Event driven: Core Audio calls back when the process list or a call app's running state changes, so it costs nothing
/// while nothing happens.
@MainActor
final class CallWatcher: ObservableObject {
    @Published private(set) var calls: [CallApp: CallActivity] = [:]
    var onChange: (() -> Void)?
    private var tap: ProcessTap?

    func start() {
        guard tap == nil else { return }
        let tap = ProcessTap { [weak self] snapshot in
            Task { @MainActor [weak self] in self?.apply(snapshot) }
        }
        self.tap = tap
        tap.start()
    }

    func stop() {
        tap?.stop()
        tap = nil
        apply([:])
    }

    private func apply(_ snapshot: [CallApp: CallActivity]) {
        guard snapshot != calls else { return }
        calls = snapshot
        onChange?()
    }
}

/// Owns the Core Audio listeners. Everything here runs on `queue`, the queue Core Audio delivers the callbacks on, so the
/// process table needs no lock; `@unchecked Sendable` rests on that.
private final class ProcessTap: @unchecked Sendable {
    private struct Process { let app: CallApp; var activity: CallActivity }

    private let queue = DispatchQueue(label: "tn.achraf.ultratranscribe.calls")
    private let publish: @Sendable ([CallApp: CallActivity]) -> Void
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    private var processes: [AudioObjectID: Process] = [:]
    private var seen: Set<AudioObjectID> = []
    private var scheduled = false
    private var running = false
    private var listener: AudioObjectPropertyListenerBlock?

    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static let selectors = [kAudioProcessPropertyIsRunningInput, kAudioProcessPropertyIsRunningOutput]

    init(publish: @escaping @Sendable ([CallApp: CallActivity]) -> Void) {
        self.publish = publish
    }

    func start() {
        queue.async { [self] in
            running = true
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.schedule() }
            listener = block
            var list = Self.address(kAudioHardwarePropertyProcessObjectList)
            _ = AudioObjectAddPropertyListenerBlock(Self.system, &list, queue, block)
            reconcile()
        }
    }

    func stop() {
        // sync, so no callback publishes after stop() returns; callbacks never wait on the main thread, so this cannot deadlock
        queue.sync { [self] in
            running = false
            guard let listener else { return }
            var list = Self.address(kAudioHardwarePropertyProcessObjectList)
            _ = AudioObjectRemovePropertyListenerBlock(Self.system, &list, queue, listener)
            for object in processes.keys { unlisten(object, listener) }
            processes = [:]
            seen = []
            self.listener = nil
        }
    }

    /// A device switch or a call joining fires a burst of callbacks; they collapse into one read and one hop to the main actor.
    private func schedule() {
        guard running, !scheduled else { return }
        scheduled = true
        queue.async { [self] in
            scheduled = false
            reconcile()
        }
    }

    private func reconcile() {
        guard running, let listener else { return }
        let objects = Set(Self.objects(Self.system, kAudioHardwarePropertyProcessObjectList))
        for gone in seen.subtracting(objects) {
            if processes.removeValue(forKey: gone) != nil { unlisten(gone, listener) }
        }
        // A bundle id never changes for a process object, so each one is identified once and only call apps get listeners.
        for object in objects.subtracting(seen) {
            guard let bundleID = Self.string(object, kAudioProcessPropertyBundleID),
                  let app = CallApp.owner(of: bundleID, safariRunning: bundleID.hasPrefix("com.apple.WebKit")
                      && !NSRunningApplication.runningApplications(withBundleIdentifier: CallApp.safari.bundleID).isEmpty),
                  Self.value(object, kAudioProcessPropertyPID) as pid_t? != ownPID else { continue }
            processes[object] = Process(app: app, activity: CallActivity(input: false, output: false))
            for selector in Self.selectors {
                var address = Self.address(selector)
                _ = AudioObjectAddPropertyListenerBlock(object, &address, queue, listener)
            }
        }
        seen = objects
        var snapshot: [CallApp: CallActivity] = [:]
        for (object, process) in processes {
            let input = (Self.value(object, kAudioProcessPropertyIsRunningInput) as UInt32? ?? 0) != 0
            let output = (Self.value(object, kAudioProcessPropertyIsRunningOutput) as UInt32? ?? 0) != 0
            processes[object]?.activity = CallActivity(input: input, output: output)
            guard input || output else { continue }
            let before = snapshot[process.app] ?? CallActivity(input: false, output: false)
            snapshot[process.app] = CallActivity(input: before.input || input, output: before.output || output)
        }
        publish(snapshot)
    }

    private func unlisten(_ object: AudioObjectID, _ listener: @escaping AudioObjectPropertyListenerBlock) {
        // The process may already be gone, in which case Core Audio dropped its listeners itself.
        for selector in Self.selectors {
            var address = Self.address(selector)
            _ = AudioObjectRemovePropertyListenerBlock(object, &address, queue, listener)
        }
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func value<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> T? {
        var address = address(selector)
        var size = UInt32(MemoryLayout<T>.size)
        let pointer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<T>.alignment)
        defer { pointer.deallocate() }
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer) == noErr else { return nil }
        return pointer.load(as: T.self)
    }

    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var text: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &text) == noErr, let text else { return nil }
        return text.takeRetainedValue() as String
    }

    private static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var address = address(selector)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }
}

/// Decides when a recording that followed a call should end. Pure: the caller feeds it the current call apps and whether
/// anyone spoke, on its own clock, and acts on the answer.
struct CallEndDetector {
    enum Decision: Equatable {
        case keepRecording
        case callEnded(CallApp)
        case silent
    }

    /// How long the call app must be fully quiet before the call counts as over. Switching headphones or devices stops
    /// both directions for a moment, so a short gap is not a hang-up.
    var grace: TimeInterval
    /// How long without speech on either side ends a recording that no call app is part of.
    var silence: TimeInterval
    /// Call apps that used the microphone during this recording, and the one that was active last.
    private(set) var remembered: Set<CallApp> = []
    private var lastActive: CallApp?
    private var quietSince: Date?
    private var lastSpeech: Date

    init(start: Date, grace: TimeInterval = 12, silence: TimeInterval = 15 * 60) {
        self.grace = grace
        self.silence = silence
        lastSpeech = start
    }

    /// A muted call keeps playing the other side, so only an app with neither input nor output has left the call.
    mutating func tick(now: Date, calls: [CallApp: CallActivity], speech: Bool) -> Decision {
        if speech { lastSpeech = now }
        for (app, activity) in calls where activity.input { remembered.insert(app) }
        if !remembered.isEmpty {
            let live = remembered.filter { calls[$0].map { $0.input || $0.output } ?? false }
            if let app = live.min(by: { $0.bundleID < $1.bundleID }) {
                lastActive = app
                quietSince = nil
                return .keepRecording
            }
            let since = quietSince ?? now
            quietSince = since
            if now.timeIntervalSince(since) >= grace, let app = lastActive ?? remembered.min(by: { $0.bundleID < $1.bundleID }) {
                // Reported once: if the person keeps recording, only the silence rule applies from here on.
                remembered = []
                lastActive = nil
                quietSince = nil
                return .callEnded(app)
            }
            return .keepRecording
        }
        let anyCall = calls.values.contains { $0.input || $0.output }
        return !anyCall && now.timeIntervalSince(lastSpeech) >= silence ? .silent : .keepRecording
    }
}
