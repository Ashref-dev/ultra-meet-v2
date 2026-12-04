import SwiftUI

/// Who is on the call: chips for the chosen people and guests, and a menu to add more. Shared by the panel (before
/// and during a recording) and a meeting's people popover.
struct ParticipantPicker: View {
    @ObservedObject var state: AppState
    @Binding var participants: [UUID]
    @Binding var guests: Int
    var compact = false
    @State private var adding: Person?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var chosen: [Person] { participants.compactMap { state.person($0) } }
    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            MonoLabel("With")
            FlowLayout(spacing: 6) {
                if chosen.isEmpty && guests == 0 {
                    Text(compact ? "Anyone" : "Anyone · voices are told apart automatically")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.secondary).frame(height: 24)
                }
                ForEach(chosen) { person in
                    PersonChip(title: person.name, initials: person.initials) { toggle(person.id) }
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.85).combined(with: .opacity))
                }
                if guests > 0 {
                    PersonChip(title: guests == 1 ? "1 other" : "\(guests) others", initials: "+\(guests)") { guests -= 1 }
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.85).combined(with: .opacity))
                }
                addMenu
            }
        }
        .animation(reduceMotion ? nil : Theme.selection, value: participants)
        .animation(reduceMotion ? nil : Theme.selection, value: guests)
        .sheet(item: $adding) { person in
            PersonEditor(state: state, person: person) { saved in if !participants.contains(saved.id) { participants.append(saved.id) } }
        }
    }
    var addMenu: some View {
        Menu {
            if !state.colleagues.isEmpty {
                ForEach(state.colleagues) { person in
                    Button { toggle(person.id) } label: {
                        if participants.contains(person.id) { Label(person.name, systemImage: "checkmark") } else { Text(person.name) }
                    }
                }
                Divider()
            }
            Button("New Person…") { adding = Person(name: "") }
            Button("Someone Not in People") { guests += 1 }
            if !participants.isEmpty || guests > 0 {
                Divider()
                Button("Anyone") { participants = []; guests = 0 }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "plus").font(.system(size: 9, weight: .bold))
                if chosen.isEmpty && guests == 0 { Text("Add") }
            }
        }
        .menuStyle(.button).buttonStyle(ControlStyle(kind: .quiet, compact: true)).menuIndicator(.hidden).fixedSize()
        .help("Who is on the call")
        .accessibilityLabel("Add people on the call")
    }
    func toggle(_ id: UUID) {
        if let index = participants.firstIndex(of: id) { participants.remove(at: index) } else { participants.append(id) }
    }
}

/// A removable person chip: initials on the colleague color, the name, and a cross on hover.
private struct PersonChip: View {
    let title: String
    let initials: String
    let remove: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Button(action: remove) {
            HStack(spacing: 5) {
                ZStack {
                    SpeakerAvatar(source: "system", size: 18, initials: initials).opacity(hovering ? 0 : 1)
                    Image(systemName: "xmark").font(.system(size: 7.5, weight: .heavy)).foregroundStyle(.white)
                        .frame(width: 18, height: 18).background(Theme.secondary, in: Circle()).opacity(hovering ? 1 : 0)
                }
                Text(title).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
            }
            .padding(.leading, 3).padding(.trailing, 8).frame(height: 24)
            .background(Theme.colleagues.opacity(hovering ? 0.16 : 0.1), in: Capsule())
        }
        .buttonStyle(PressStyle())
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : Theme.feedback, value: hovering)
        .help("Remove \(title)")
        .accessibilityLabel("Remove \(title)")
    }
}

/// The people heard in a meeting, in its header. Click to change who was on the call and identify voices again.
struct MeetingPeopleStrip: View {
    @ObservedObject var state: AppState
    let meeting: Meeting
    @State private var open = false
    struct Speaker: Hashable { let source: String; let name: String; let initials: String? }
    var speakers: [Speaker] {
        var seen = Set<String>()
        return meeting.keptSegments.compactMap { line in
            let name = line.speaker
            guard seen.insert(name).inserted else { return nil }
            let initials = line.person.flatMap { state.person($0)?.initials } ?? line.name.map { Person(name: $0).initials }
            return Speaker(source: line.source, name: name, initials: initials)
        }
        .sorted { ($0.source == "microphone" ? 0 : 1) < ($1.source == "microphone" ? 0 : 1) }
    }
    var body: some View {
        let speakers = self.speakers
        Button { open.toggle() } label: {
            HStack(spacing: 8) {
                HStack(spacing: -6) {
                    ForEach(speakers.prefix(5), id: \.self) { SpeakerAvatar(source: $0.source, size: 20, initials: $0.initials).overlay(Circle().stroke(Theme.paper, lineWidth: 2)) }
                }
                MonoLabel(label(speakers))
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).foregroundStyle(Theme.secondary)
            }
            .padding(.horizontal, 6).padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowStyle())
        .help("Who was on this call")
        .popover(isPresented: $open, arrowEdge: .bottom) { MeetingPeopleEditor(state: state, meetingID: meeting.id) }
    }
    func label(_ speakers: [Speaker]) -> String {
        let names = speakers.map(\.name)
        return names.count <= 3 ? names.joined(separator: " · ") : names.prefix(2).joined(separator: " · ") + " · +\(names.count - 2)"
    }
}

/// Popover: who was on the call, and voice identification run again with that.
private struct MeetingPeopleEditor: View {
    @ObservedObject var state: AppState
    let meetingID: UUID
    var meeting: Meeting? { state.meetings.first { $0.id == meetingID } }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Who was on this call").font(.system(size: 14, weight: .semibold))
            ParticipantPicker(state: state, participants: Binding(get: { meeting?.participants ?? [] }, set: { value in state.update(meetingID) { $0.participants = value.isEmpty ? nil : value } }),
                              guests: Binding(get: { meeting?.guests ?? 0 }, set: { value in state.update(meetingID) { $0.guests = value > 0 ? value : nil } }), compact: true)
            Divider()
            HStack(spacing: 10) {
                if state.identifyingID == meetingID {
                    DotProgress(value: nil, dots: 12).frame(width: 60, height: 5)
                    Text("Telling voices apart…").font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
                } else {
                    Text(blocker ?? "Names colleague lines again, using who was on the call and the voices you taught.")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button("Identify Voices") { state.identifyVoicesAgain(meetingID) }
                    .buttonStyle(ControlStyle(kind: .primary, compact: true)).disabled(blocker != nil || state.identifyingID != nil)
            }
        }
        .padding(16).frame(width: 380)
        .background(Theme.background)
        .tint(Theme.orange)
    }
    var blocker: String? {
        guard let meeting else { return "" }
        if meeting.audioDeleted { return "This meeting’s audio was deleted, so voices can’t be identified again." }
        if state.isProtected(meetingID) { return "Available when the meeting finishes processing." }
        if !meeting.segments.contains(where: { $0.source == "system" }) { return "No Mac audio lines to identify." }
        return nil
    }
}

/// The "who is this" menu on a colleague's name in a transcript.
struct SpeakerMenuContent: View {
    @ObservedObject var state: AppState
    let label: (UUID?) -> Void
    let labelTurn: (UUID?) -> Void
    let newPerson: () -> Void
    var current: UUID?
    var body: some View {
        if !state.colleagues.isEmpty {
            Section("This voice is") {
                ForEach(state.colleagues) { person in
                    Button { label(person.id) } label: {
                        if current == person.id { Label(person.name, systemImage: "checkmark") } else { Text(person.name) }
                    }
                }
            }
        }
        Button("New Person…", action: newPerson)
        if current != nil { Button("Not Sure") { label(nil) } }
        if !state.colleagues.isEmpty {
            Divider()
            Menu("Only This Turn") {
                ForEach(state.colleagues) { person in Button(person.name) { labelTurn(person.id) } }
            }
        }
    }
}
