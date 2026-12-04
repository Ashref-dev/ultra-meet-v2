import EventKit

/// The calendar event happening when a recording starts: its title and attendees. Asks for Calendar access only when
/// the user turns the option on.
enum CalendarLookup {
    private static let store = EKEventStore()
    static var allowed: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }
    static func requestAccess() async -> Bool {
        (try? await store.requestFullAccessToEvents()) ?? false
    }
    /// The timed event under way now (or starting within five minutes), the one that started last when several are.
    static func current(at date: Date = Date()) -> (title: String, attendees: [String])? {
        guard allowed else { return nil }
        let predicate = store.predicateForEvents(withStart: date.addingTimeInterval(-6 * 3600), end: date.addingTimeInterval(300), calendars: nil)
        let event = store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.startDate <= date.addingTimeInterval(300) && $0.endDate > date }
            .max { $0.startDate < $1.startDate }
        guard let event else { return nil }
        let attendees = (event.attendees ?? []).filter { !$0.isCurrentUser }.compactMap { participant -> String? in
            let name = participant.name?.trimmingCharacters(in: .whitespaces) ?? ""
            return name.isEmpty || name.contains("@") ? nil : name
        }
        return (event.title?.trimmingCharacters(in: .whitespaces) ?? "", attendees)
    }
}
