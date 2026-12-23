import Foundation

protocol CalendarService {
  /// True when access was already granted, so loading cannot show a permission prompt.
  func authorized(_ kind: SyncKind) -> Bool
  /// All calendars with their events. The store leaves out what the user turned off.
  func events(from: Date, to: Date) async throws -> ([SyncSource], [Appointment])
  /// All lists with their reminders, so a missing reminder always means it was deleted.
  func reminders() async throws -> ([SyncSource], [WorkItem])
  func setCompleted(_ id: String, _ done: Bool) throws
}
final class FakeCalendarService: CalendarService {
  var sources: [SyncSource] = []
  var events: [Appointment] = [], reminders: [WorkItem] = []
  var denied: Set<SyncKind> = []
  var completions: [String: Bool] = [:]
  func authorized(_ kind: SyncKind) -> Bool { !denied.contains(kind) }
  func events(from: Date, to: Date) async throws -> ([SyncSource], [Appointment]) {
    if denied.contains(.calendar) { throw CalendarFailure.denied(.calendar) }
    return (sources.filter { $0.kind == .calendar }, events)
  }
  func reminders() async throws -> ([SyncSource], [WorkItem]) {
    if denied.contains(.reminders) { throw CalendarFailure.denied(.reminders) }
    return (sources.filter { $0.kind == .reminders }, reminders)
  }
  func setCompleted(_ id: String, _ done: Bool) { completions[id] = done }
}
enum CalendarFailure: LocalizedError {
  case denied(SyncKind)
  case missing, unavailable
  var errorDescription: String? {
    switch self {
    case .denied(let kind):
      "Allow \(kind == .calendar ? "Calendar" : "Reminders") access in System Settings under Privacy & Security, then try again."
    case .missing: "The linked reminder could not be found."
    case .unavailable: "Reminders could not be read. Nothing was changed. Please try again."
    }
  }
}
#if os(macOS)
  import AppKit
  import EventKit
  nonisolated private struct RawEvent: Sendable {
    let title: String, id: String
    let start: Date, end: Date
    let allDay: Bool
    let calendar: String?
  }
  nonisolated private struct RawReminder: Sendable {
    let title: String, id: String
    let due: DateComponents?
    let done: Bool
    let modified: Date?
    let list: String?
  }
  nonisolated private struct StoreBox: @unchecked Sendable { let store: EKEventStore }
  final class AppleCalendarService: CalendarService {
    private lazy var store = EKEventStore()
    func authorized(_ kind: SyncKind) -> Bool {
      EKEventStore.authorizationStatus(for: kind == .calendar ? .event : .reminder) == .fullAccess
    }
    func events(from: Date, to: Date) async throws -> ([SyncSource], [Appointment]) {
      guard try await store.requestFullAccessToEvents() else {
        throw CalendarFailure.denied(.calendar)
      }
      // Reading leaves the main actor and returns plain values, never EventKit objects.
      let box = StoreBox(store: store)
      let events = await Task.detached {
        box.store.events(
          matching: box.store.predicateForEvents(withStart: from, end: to, calendars: nil)
        ).map {
          RawEvent(
            title: $0.title ?? "Event", id: $0.calendarItemIdentifier, start: $0.startDate,
            end: $0.endDate, allDay: $0.isAllDay, calendar: $0.calendar?.calendarIdentifier)
        }
      }.value
      return (
        sources(.calendar),
        events.map {
          Appointment(
            title: $0.title, start: $0.start,
            duration: Int($0.end.timeIntervalSince($0.start) / 60),
            allDay: $0.allDay, externalID: $0.id, calendarID: $0.calendar)
        }
      )
    }
    func reminders() async throws -> ([SyncSource], [WorkItem]) {
      guard try await store.requestFullAccessToReminders() else {
        throw CalendarFailure.denied(.reminders)
      }
      let reminders: [RawReminder]? = await withCheckedContinuation { continuation in
        _ = store.fetchReminders(matching: store.predicateForReminders(in: nil)) {
          @Sendable items in
          continuation.resume(
            returning: items?.map {
              RawReminder(
                title: $0.title ?? "Reminder", id: $0.calendarItemIdentifier,
                due: $0.dueDateComponents, done: $0.isCompleted, modified: $0.lastModifiedDate,
                list: $0.calendar?.calendarIdentifier)
            })
        }
      }
      guard let reminders else { throw CalendarFailure.unavailable }
      let yearAgo = Date(timeIntervalSinceNow: -365 * 86400)
      return (
        sources(.reminders),
        reminders.map {
          WorkItem(
            title: $0.title, deadline: $0.due.flatMap { Calendar.current.date(from: $0) },
            done: $0.done, touched: $0.modified ?? yearAgo, reminderID: $0.id, listID: $0.list)
        }
      )
    }
    private func sources(_ kind: SyncKind) -> [SyncSource] {
      store.calendars(for: kind == .calendar ? .event : .reminder).map {
        SyncSource(
          id: $0.calendarIdentifier, kind: kind, title: $0.title,
          account: $0.source?.title ?? "Other", color: Self.rgb($0.cgColor))
      }.sorted {
        ($0.account, $0.title.localizedLowercase) < ($1.account, $1.title.localizedLowercase)
      }
    }
    private static func rgb(_ color: CGColor?) -> Int {
      guard let color = color.flatMap({ NSColor(cgColor: $0) })?.usingColorSpace(.sRGB) else {
        return 0x8e8e93
      }
      return [color.redComponent, color.greenComponent, color.blueComponent].reduce(0) {
        $0 << 8 | Int((min(1, max(0, $1)) * 255).rounded())
      }
    }
    func setCompleted(_ id: String, _ done: Bool) throws {
      guard let r = store.calendarItem(withIdentifier: id) as? EKReminder else {
        throw CalendarFailure.missing
      }
      r.isCompleted = done
      try store.save(r, commit: true)
    }
  }
#endif
