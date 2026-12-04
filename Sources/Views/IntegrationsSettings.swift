import AppKit
import SwiftUI

/// Slack huddle names, the calendar, an export folder and the command-line tool. Each is off until turned on.
struct IntegrationsSettings: View {
    @ObservedObject var state: AppState
    @State private var accessibility = SlackHuddle.trusted
    @State private var calendar = CalendarLookup.allowed
    @State private var tool = CommandLineTool.state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSection(title: "Slack huddles", footer: "While you record a huddle, Ultra Transcribe reads who is in it and who Slack shows talking, through Accessibility. Nothing is sent anywhere. With one other person in the huddle, every colleague line gets their name.") {
                SettingsToggle(title: "Names from Slack huddles", detail: "Fills in who is on the call and names colleague lines from Slack’s speaking indicator.", isOn: Binding(get: { state.preferences.slackNames }, set: { on in
                    state.preferences.slackNames = on
                    if on && !SlackHuddle.trusted { SlackHuddle.requestTrust() }
                }))
                if state.preferences.slackNames {
                    RowDivider()
                    SettingsRow(title: "Accessibility", detail: accessibility ? "Allowed" : "Not allowed yet. Allow Ultra Transcribe in System Settings, then come back.") {
                        if accessibility { MonoLabel("Allowed", color: Theme.youText) }
                        else { Button("Open…") { open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") }.buttonStyle(ControlStyle(compact: true)) }
                    }
                    .transition(.opacity)
                }
            }
            SettingsSection(title: "Calendar", footer: "Read on this Mac only. Useful when calls come from calendar invites; Slack calls usually have no event.") {
                SettingsToggle(title: "Use the event happening now", detail: "Names automatically titled meetings after the event, and adds its attendees to who is on the call.", isOn: Binding(get: { state.preferences.useCalendar }, set: { on in
                    state.preferences.useCalendar = on
                    guard on, !CalendarLookup.allowed else { return }
                    Task {
                        calendar = await CalendarLookup.requestAccess()
                        if !calendar { state.preferences.useCalendar = false }
                    }
                }))
                if state.preferences.useCalendar && !calendar {
                    RowDivider()
                    SettingsRow(title: "Calendar access", detail: "Not allowed. Allow Ultra Transcribe in System Settings → Privacy & Security → Calendars.") {
                        Button("Open…") { open("x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") }.buttonStyle(ControlStyle(compact: true))
                    }
                }
            }
            SettingsSection(title: "Export folder", footer: "Each finished meeting is saved as Markdown with Obsidian properties (date, duration, speakers, tags), and updated when its notes change. A copy you edit in the folder is never overwritten.") {
                SettingsToggle(title: "Save every meeting to a folder", detail: state.preferences.exportFolder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "For example your Obsidian vault.", isOn: Binding(get: { state.preferences.exportFolder != nil }, set: { on in
                    if on { chooseFolder() } else { state.preferences.exportFolder = nil }
                }))
                if state.preferences.exportFolder != nil {
                    RowDivider()
                    SettingsRow(title: "Folder") {
                        HStack(spacing: 6) {
                            Button("Show in Finder") { if let path = state.preferences.exportFolder { NSWorkspace.shared.open(URL(fileURLWithPath: path)) } }.buttonStyle(ControlStyle(kind: .quiet, compact: true))
                            Button("Change…") { chooseFolder() }.buttonStyle(ControlStyle(compact: true))
                        }
                    }
                    RowDivider()
                    SettingsRow(title: "Save existing meetings", detail: "Writes every transcribed meeting now, skipping copies you edited.") {
                        Button("Save All") { state.exportAll() }.buttonStyle(ControlStyle(compact: true))
                    }
                }
            }
            SettingsSection(title: "Command line", footer: "ultra list, ultra search pricing, ultra show latest, ultra start, ultra stop. Run ultra help for everything.") {
                SettingsRow(title: "ultra", detail: tool.detail) {
                    switch tool {
                    case .installed: Button("Remove") { tool = CommandLineTool.uninstall() }.buttonStyle(ControlStyle(kind: .quiet, compact: true))
                    case .unavailable: EmptyView()
                    default: Button("Install") { tool = CommandLineTool.install() }.buttonStyle(ControlStyle(kind: .primary, compact: true))
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : Theme.selection, value: state.preferences.slackNames)
        .animation(reduceMotion ? nil : Theme.selection, value: state.preferences.exportFolder)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            accessibility = SlackHuddle.trusted
            calendar = CalendarLookup.allowed
        }
    }
    func open(_ string: String) { if let url = URL(string: string) { NSWorkspace.shared.open(url) } }
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Choose the folder that receives a Markdown copy of every meeting."
        NSApp.activate()
        if panel.runModal() == .OK, let url = panel.url { state.preferences.exportFolder = url.path }
    }
}

/// The bundled `ultra` tool, linked from ~/.local/bin so it never needs an administrator password.
enum CommandLineTool: Equatable {
    case notInstalled, installed, blocked(String), unavailable
    static let link = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/ultra")
    static var binary: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/ultra") }
    static var state: CommandLineTool {
        guard FileManager.default.isExecutableFile(atPath: binary.path) else { return .unavailable }
        guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path) else {
            return FileManager.default.fileExists(atPath: link.path) ? .blocked("Another file is already at ~/.local/bin/ultra.") : .notInstalled
        }
        return destination == binary.path ? .installed : .notInstalled
    }
    var detail: String {
        switch self {
        case .notInstalled: return "Read, search and export meetings from Terminal, and start or stop recording."
        case .installed: return "Installed at ~/.local/bin/ultra. Add ~/.local/bin to your PATH if your shell can’t find it."
        case .blocked(let reason): return reason
        case .unavailable: return "Available in the installed app."
        }
    }
    static func install() -> CommandLineTool {
        do {
            try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil { try FileManager.default.removeItem(at: link) }
            guard !FileManager.default.fileExists(atPath: link.path) else { return .blocked("Another file is already at ~/.local/bin/ultra.") }
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: binary)
            return state
        } catch { return .blocked("Couldn’t install: \(error.localizedDescription)") }
    }
    static func uninstall() -> CommandLineTool {
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil { try? FileManager.default.removeItem(at: link) }
        return state
    }
}
