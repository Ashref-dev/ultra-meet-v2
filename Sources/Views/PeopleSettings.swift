import SwiftUI

/// The people the user meets: who they are, what they're called, and whether their voice is known.
struct PeopleSettings: View {
    @ObservedObject var state: AppState
    @State private var editing: Person?
    @State private var removing: Person?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSection(title: "You", footer: "AI notes use your name and nicknames to tell you apart from colleagues, even one who shares your first name.") {
                if let me = state.me {
                    PersonRow(person: me, source: "microphone", edit: { editing = me })
                } else {
                    InlineHint(symbol: "person.crop.circle.badge.plus", text: "Add your name, so notes know who you are.", action: ("Add Me", { editing = Person(name: NSFullUserName(), isMe: true) }))
                        .padding(12)
                }
            }
            SettingsSection(title: "Voices") {
                SettingsToggle(title: "Recognize colleagues by voice", detail: "Tells the voices on your Mac audio apart and names the people below. Runs on this Mac; voiceprints never leave it.", isOn: $state.preferences.identifyVoices)
            }
            SettingsSection(title: "People", footer: "Click a colleague’s name in any transcript to say who it is; their voice is learned from that meeting. A name is filled in only on a clear match, and you can always correct it.") {
                if state.colleagues.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "person.2").font(.system(size: 18, weight: .light)).foregroundStyle(Theme.orange)
                        Text("No one yet").font(.system(size: 13, weight: .medium))
                        Text("Add the people you meet, or name a voice in a transcript.").font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 20)
                } else {
                    ForEach(Array(state.colleagues.enumerated()), id: \.element.id) { index, person in
                        if index > 0 { RowDivider() }
                        PersonRow(person: person, source: "system", edit: { editing = person }, forgetVoice: person.hasVoice ? { forgetVoice(person) } : nil, remove: { removing = person })
                            .transition(.opacity)
                    }
                }
                RowDivider()
                HStack {
                    Button { editing = Person(name: "") } label: { Label("New Person", systemImage: "plus") }
                        .buttonStyle(ControlStyle(kind: .quiet, compact: true))
                    Spacer()
                }
                .padding(.horizontal, 4).frame(minHeight: 40)
            }
        }
        .animation(reduceMotion ? nil : Theme.selection, value: state.people)
        .sheet(item: $editing) { person in PersonEditor(state: state, person: person) }
        .confirmationDialog("Remove \(removing?.name ?? "this person")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) { if let removing { state.removePerson(removing.id) }; removing = nil }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: { Text("Their voiceprint is forgotten. Transcripts keep the name they were labeled with.") }
    }
    func forgetVoice(_ person: Person) {
        var person = person
        person.voiceprint = nil
        person.voiceMeetings = 0
        state.savePerson(person)
    }
}

private struct PersonRow: View {
    let person: Person
    let source: String
    let edit: () -> Void
    var forgetVoice: (() -> Void)?
    var remove: (() -> Void)?
    var body: some View {
        HStack(spacing: 12) {
            SpeakerAvatar(source: source, size: 28, initials: person.initials.isEmpty ? nil : person.initials)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(person.name).font(.system(size: 13, weight: .medium))
                    if !person.role.isEmpty { Text(person.role).font(.system(size: 12)).foregroundStyle(Theme.secondary) }
                }
                if !person.aliases.isEmpty {
                    Text("Also called \(person.aliases.joined(separator: ", "))").font(.system(size: 11.5)).foregroundStyle(Theme.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if !person.isMe {
                if person.hasVoice {
                    Label(person.voiceMeetings == 1 ? "Voice known" : "Voice · \(person.voiceMeetings) meetings", systemImage: "waveform")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.youText)
                        .help("Recognized by voice, learned from \(person.voiceMeetings) meeting\(person.voiceMeetings == 1 ? "" : "s")")
                } else {
                    MonoLabel("No voice yet")
                }
            }
            if forgetVoice != nil || remove != nil {
                MoreMenu(label: "Actions for \(person.name)") {
                    Button("Edit…", action: edit)
                    if let forgetVoice { Button("Forget Voice", action: forgetVoice) }
                    if let remove { Divider(); Button("Remove…", role: .destructive, action: remove) }
                }
            } else {
                Button("Edit", action: edit).buttonStyle(ControlStyle(kind: .quiet, compact: true))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: edit)
    }
}

/// Name, role and nicknames of one person. Saving a new person also returns it, for naming a voice right away.
struct PersonEditor: View {
    @ObservedObject var state: AppState
    @State var person: Person
    var saved: (Person) -> Void = { _ in }
    @State private var aliases = ""
    @Environment(\.dismiss) private var dismiss
    private enum Field { case name, role, aliases }
    @FocusState private var focus: Field?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var isNew: Bool { !state.people.contains { $0.id == person.id } }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                SpeakerAvatar(source: person.isMe ? "microphone" : "system", size: 30, initials: person.initials.isEmpty ? nil : person.initials)
                    .animation(reduceMotion ? nil : Theme.feedback, value: person.initials)
                Text(isNew ? (person.isMe ? "About you" : "New person") : person.name).font(.system(size: 18, weight: .semibold)).lineLimit(1)
            }
            VStack(alignment: .leading, spacing: 8) {
                MonoLabel("Name")
                input("Full name, as you want it written", text: $person.name, field: .name)
            }
            VStack(alignment: .leading, spacing: 8) {
                MonoLabel("Role")
                input("Optional, e.g. CTO or Client", text: $person.role, field: .role)
            }
            VStack(alignment: .leading, spacing: 8) {
                MonoLabel("Also called")
                input("Nicknames or first names, comma-separated", text: $aliases, field: .aliases)
                Text(person.isMe ? "How colleagues address you on calls, for example your first name." : "How people address them on calls. Notes and spelling fixes use these.")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
            }
            HStack {
                if !isNew && !person.isMe {
                    Text(person.hasVoice ? "Voice learned from \(person.voiceMeetings) meeting\(person.voiceMeetings == 1 ? "" : "s")." : "No voice learned yet.")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
                }
                Spacer()
                GlassControls {
                    HStack(spacing: 8) {
                        Button("Cancel") { dismiss() }.buttonStyle(ControlStyle(compact: true)).keyboardShortcut(.cancelAction)
                        Button(isNew ? "Add" : "Save") { save() }
                            .buttonStyle(ControlStyle(kind: .primary, compact: true)).keyboardShortcut(.defaultAction)
                            .disabled(person.name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
        }
        .padding(20).frame(width: 440).background(Theme.background.ignoresSafeArea())
        .tint(Theme.orange)
        .animation(reduceMotion ? nil : Theme.feedback, value: focus)
        .onAppear {
            aliases = person.aliases.joined(separator: ", ")
            focus = person.name.isEmpty ? .name : nil
        }
    }
    private func input(_ prompt: String, text: Binding<String>, field: Field) -> some View {
        TextField("", text: text, prompt: Text(prompt))
            .textFieldStyle(.plain).font(.system(size: 13)).focusEffectDisabled()
            .focused($focus, equals: field)
            .padding(.horizontal, 10).frame(height: Theme.controlHeight)
            .field(focused: focus == field)
            .onSubmit(save)
    }
    func save() {
        guard !person.name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        person.aliases = aliases.components(separatedBy: ",")
        state.savePerson(person)
        if let stored = state.people.first(where: { $0.id == person.id }) { saved(stored) }
        dismiss()
    }
}
