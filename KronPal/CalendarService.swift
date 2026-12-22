import Foundation

protocol CalendarService {
  /// True when access was already granted, so fetching cannot show a permission prompt.
  var authorized: Bool { get }
  func fetch(from: Date, to: Date) async throws -> ([Appointment], [WorkItem])
  func setCompleted(_ id: String, _ done: Bool) throws
}
final class FakeCalendarService: CalendarService {
  var events: [Appointment] = [], reminders: [WorkItem] = []
  var denied = false
  var authorized: Bool { !denied }
  var completions: [String: Bool] = [:]
  func fetch(from: Date, to: Date) async throws -> ([Appointment], [WorkItem]) {
    if denied { throw CalendarFailure.denied }
    return (events, reminders)
  }
  func setCompleted(_ id: String, _ done: Bool) { completions[id] = done }
}
enum CalendarFailure: LocalizedError {
  case denied, missing, unavailable
  var errorDescription: String? {
    switch self {
    case .denied:
      "Allow Calendar and Reminders access in System Settings under Privacy & Security, then try again."
    case .missing: "The linked reminder could not be found."
    case .unavailable: "Reminders could not be read. Nothing was changed. Please try again."
    }
  }
}
extension Store {
  /// Refreshes an existing connection without ever prompting.
  func refreshConnection() async {
    if connected && service.authorized { await connect() }
  }
  func connect() async {
    do {
      let (events, reminders) = try await service.fetch(from: day(-365), to: day(366))
      // Finished in Apple Reminders while it was in focus here: keep the time, end the session.
      if let current, reminders.contains(where: { $0.done && $0.reminderID == current.reminderID })
      {
        checkpoint()
        data.session = nil
        lastCompleted = current
      }
      var copy = data
      copy.events.removeAll { $0.externalID != nil }
      copy.events += events
      for item in reminders {
        if let id = item.reminderID, let i = copy.tasks.firstIndex(where: { $0.reminderID == id }) {
          copy.tasks[i].title = item.title
          copy.tasks[i].done = item.done
          copy.tasks[i].deadline = item.deadline
        } else if !item.done, !copy.hiddenReminders.contains(item.reminderID ?? "") {
          copy.tasks.append(item)
        }
      }
      // Reminders deleted in Apple Reminders: keep anything the user worked on or planned here.
      let known = Set(reminders.compactMap(\.reminderID))
      let used = Set(
        copy.log.map(\.taskID) + copy.tasks.compactMap(\.parentID)
          + [copy.session?.taskID].compactMap { $0 })
      copy.tasks.removeAll {
        $0.reminderID.map { !known.contains($0) } == true && $0.start == nil
          && !used.contains($0.id)
      }
      for i in copy.tasks.indices
      where copy.tasks[i].reminderID.map({ !known.contains($0) }) == true {
        copy.tasks[i].reminderID = nil
      }
      copy.syncEnabled = true
      data = copy
      errorMessage = nil
    } catch { errorMessage = error.localizedDescription }
  }
}
#if os(macOS)
  import EventKit
  nonisolated private struct RawEvent: Sendable {
    let title: String, id: String
    let start: Date, end: Date
    let allDay: Bool
  }
  nonisolated private struct RawReminder: Sendable {
    let title: String, id: String
    let due: DateComponents?
    let done: Bool
    let modified: Date?
  }
  nonisolated private struct StoreBox: @unchecked Sendable { let store: EKEventStore }
  final class AppleCalendarService: CalendarService {
    private lazy var store = EKEventStore()
    var authorized: Bool {
      EKEventStore.authorizationStatus(for: .event) == .fullAccess
        && EKEventStore.authorizationStatus(for: .reminder) == .fullAccess
    }
    func fetch(from: Date, to: Date) async throws -> ([Appointment], [WorkItem]) {
      guard try await store.requestFullAccessToEvents(),
        try await store.requestFullAccessToReminders()
      else { throw CalendarFailure.denied }
      // Both reads leave the main actor and return plain values, never EventKit objects.
      let box = StoreBox(store: store)
      let events = await Task.detached {
        box.store.events(
          matching: box.store.predicateForEvents(withStart: from, end: to, calendars: nil)
        ).map {
          RawEvent(
            title: $0.title ?? "Event", id: $0.calendarItemIdentifier, start: $0.startDate,
            end: $0.endDate, allDay: $0.isAllDay)
        }
      }.value
      let reminders: [RawReminder]? = await withCheckedContinuation { continuation in
        _ = store.fetchReminders(matching: store.predicateForReminders(in: nil)) {
          @Sendable items in
          continuation.resume(
            returning: items?.map {
              RawReminder(
                title: $0.title ?? "Reminder", id: $0.calendarItemIdentifier,
                due: $0.dueDateComponents, done: $0.isCompleted, modified: $0.lastModifiedDate)
            })
        }
      }
      guard let reminders else { throw CalendarFailure.unavailable }
      return (
        events.map {
          Appointment(
            title: $0.title, start: $0.start,
            duration: Int($0.end.timeIntervalSince($0.start) / 60),
            allDay: $0.allDay, externalID: $0.id)
        },
        reminders.map {
          WorkItem(
            title: $0.title, deadline: $0.due.flatMap { Calendar.current.date(from: $0) },
            done: $0.done, touched: $0.modified ?? from, reminderID: $0.id)
        }
      )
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
