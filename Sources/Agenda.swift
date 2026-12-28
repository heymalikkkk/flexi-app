import AppKit
import EventKit

struct AgendaItem: Identifiable {
    let id: String
    let title: String
    let time: Date?          // nil = all day, or a reminder without a time
    let color: NSColor
    let isReminder: Bool
}

/// Calendar events and reminders for one day. Nothing is read until it is turned on in Settings.
final class Agenda: ObservableObject {
    @Published var day = Calendar.current.startOfDay(for: Date()) { didSet { reload() } }
    @Published var items: [AgendaItem] = []
    private lazy var store = EKEventStore()
    private var observing = false
    private var generation = 0

    static func allowed(_ t: EKEntityType) -> Bool { EKEventStore.authorizationStatus(for: t) == .fullAccess }
    static func undecided(_ t: EKEntityType) -> Bool { EKEventStore.authorizationStatus(for: t) == .notDetermined }

    /// Asks macOS for whatever is turned on but not decided yet.
    func requestIfNeeded() {
        let done: (Bool, Error?) -> Void = { [weak self] _, _ in
            DispatchQueue.main.async { self?.objectWillChange.send(); self?.reload() }
        }
        if Pref.on(Pref.calendar), Self.undecided(.event) { store.requestFullAccessToEvents(completion: done) }
        if Pref.on(Pref.reminders), Self.undecided(.reminder) { store.requestFullAccessToReminders(completion: done) }
    }

    func reload() {
        generation += 1
        let g = generation
        let events = Pref.on(Pref.calendar) && Self.allowed(.event)
        let reminders = Pref.on(Pref.reminders) && Self.allowed(.reminder)
        guard events || reminders else { items = []; return }
        if !observing {
            observing = true
            NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) {
                [weak self] _ in self?.reload()
            }
        }
        let cal = Calendar.current
        let start = day, end = cal.date(byAdding: .day, value: 1, to: day)!
        let today = cal.isDateInToday(day)
        var list: [AgendaItem] = []
        if events {
            list = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
                .filter { !today || $0.isAllDay || $0.endDate > Date() }      // today: hide what's over
                .map { AgendaItem(id: "\($0.calendarItemIdentifier)-\($0.startDate.timeIntervalSince1970)",
                                  title: $0.title ?? "Untitled", time: $0.isAllDay ? nil : $0.startDate,
                                  color: $0.calendar.color, isReminder: false) }
        }
        let sorted = { (l: [AgendaItem]) in l.sorted { ($0.time ?? .distantPast) < ($1.time ?? .distantPast) } }
        guard reminders else { items = sorted(list); return }
        let p = store.predicateForIncompleteReminders(withDueDateStarting: today ? nil : start, ending: end,
                                                      calendars: nil)
        store.fetchReminders(matching: p) { [weak self] found in
            let more = (found ?? []).map { r in
                AgendaItem(id: r.calendarItemIdentifier, title: r.title ?? "Untitled",
                           time: r.dueDateComponents?.hour == nil ? nil : r.dueDateComponents.flatMap(cal.date(from:)),
                           color: r.calendar.color, isReminder: true)
            }
            DispatchQueue.main.async {
                guard let self, self.generation == g else { return }
                self.items = sorted(list + more)
            }
        }
    }

    func complete(_ item: AgendaItem) {
        guard item.isReminder, let r = store.calendarItem(withIdentifier: item.id) as? EKReminder else { return }
        r.isCompleted = true
        if (try? store.save(r, commit: true)) != nil { items.removeAll { $0.id == item.id } }
    }
}
