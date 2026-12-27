import Foundation

protocol CalendarService {
  /// True when access was already granted, so loading cannot show a permission prompt.
  func authorized(_ kind: SyncKind) -> Bool
  /// All calendars with their events. The store leaves out what the user turned off.
  func events(from: Date, to: Date) async throws -> ([SyncSource], [Appointment])
  /// All lists with their reminders, so a missing reminder always means it was deleted.
  /// Also returns the ID that each reminder has on this device only, with the one it has everywhere,
  /// and which of them repeat.
  func reminders() async throws -> ([SyncSource], [WorkItem], [String: String], Set<String>)
  /// `local` is the ID the reminder has on this device, if it is known.
  /// `date` is when it was done, which can be long before this is sent.
  func setCompleted(_ id: String, local: String?, _ done: Bool, at date: Date?) throws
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
  /// IDs on this device, if they differ.
  var localIDs: [String: String] = [:]
  var repeating: Set<String> = []
  /// Runs after the reminders were read, but before the answer arrives.
  var onAnswer: (() async -> Void)?
  func reminders() async throws -> ([SyncSource], [WorkItem], [String: String], Set<String>) {
    let (sources, reminders) = (sources, reminders)
    if let onAnswer {
      self.onAnswer = nil
      await onAnswer()
    }
    if denied.contains(.reminders) { throw CalendarFailure.denied(.reminders) }
    let keys = reminders.compactMap(\.reminderID)
    let ids = localIDs.merging(
      keys.filter { !localIDs.values.contains($0) }.map { ($0, $0) }, uniquingKeysWith: { $1 })
    return (
      sources.filter { $0.kind == .reminders }, reminders, ids.filter { keys.contains($0.value) },
      repeating
    )
  }
  var failure: Error?
  private(set) var completedLocalID: String?
  private(set) var completionDates: [String: Date] = [:]
  func setCompleted(_ id: String, local: String?, _ done: Bool, at date: Date?) throws {
    if let failure { throw failure }
    completedLocalID = local
    completions[id] = done
    completionDates[id] = date
  }
}
enum CalendarFailure: LocalizedError {
  case denied(SyncKind)
  case missing, unavailable
  /// Completed or reopened here, but not in Apple Reminders yet.
  case unsent(String)
  var errorDescription: String? {
    switch self {
    case .denied(let kind):
      "Allow \(kind == .calendar ? "Calendar" : "Reminders") access in System Settings under Privacy & Security, then try again."
    case .missing: "The linked reminder could not be found."
    case .unsent(let title):
      "“\(title)” could not be updated in Apple Reminders. KronPal keeps your change and tries again."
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
    let details: EventDetails
  }
  nonisolated private struct RawReminder: Sendable {
    let title: String, id: String
    let shared: String?
    let due: DateComponents?
    let done: Bool
    let completed: Date?
    let modified: Date?
    let list: String?
    let repeats: Bool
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
        ).filter { !Self.isOff($0) }.map {
          RawEvent(
            title: $0.title ?? "Event", id: $0.calendarItemIdentifier, start: $0.startDate,
            end: $0.endDate, allDay: $0.isAllDay, calendar: $0.calendar?.calendarIdentifier,
            details: EventDetails(isFree: $0.availability == .free ? true : nil))
        }
      }.value
      return (
        sources(.calendar),
        events.map {
          Appointment(
            title: $0.title, start: $0.start,
            duration: Int($0.end.timeIntervalSince($0.start) / 60),
            allDay: $0.allDay, externalID: $0.id, calendarID: $0.calendar, details: $0.details)
        }
      )
    }
    /// Canceled, or an invitation the user declined. Apple Calendar hides those as well.
    nonisolated private static func isOff(_ event: EKEvent) -> Bool {
      event.status == .canceled
        || event.hasAttendees
          && event.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined }
            == true
    }
    func reminders() async throws -> ([SyncSource], [WorkItem], [String: String], Set<String>) {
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
                shared: $0.calendarItemExternalIdentifier, due: $0.dueDateComponents,
                done: $0.isCompleted, completed: $0.completionDate, modified: $0.lastModifiedDate,
                list: $0.calendar?.calendarIdentifier, repeats: $0.hasRecurrenceRules)
            })
        }
      }
      guard let reminders else { throw CalendarFailure.unavailable }
      let yearAgo = Date(timeIntervalSinceNow: -365 * 86400)
      // Copies of a reminder can share their ID, such as the finished ones of a repeating reminder.
      // The open one gets it, the others are only known on this device.
      var keys: [String: String] = [:]
      var used: Set<String> = []
      for r in reminders.sorted(by: { !$0.done && $1.done }) {
        let shared = r.shared.flatMap { $0.isEmpty || used.contains($0) ? nil : $0 }
        let key = shared ?? "local:" + r.id
        keys[r.id] = key
        used.insert(key)
      }
      return (
        sources(.reminders),
        reminders.map {
          WorkItem(
            title: $0.title, deadline: $0.due.flatMap { Calendar.current.date(from: $0) },
            done: $0.done, completed: $0.completed, touched: $0.modified ?? yearAgo, reminderID: keys[$0.id], listID: $0.list)
        }, keys, Set(reminders.filter(\.repeats).compactMap { keys[$0.id] })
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
    func setCompleted(_ id: String, local: String?, _ done: Bool, at date: Date?) throws {
      let local = local.flatMap { store.calendarItem(withIdentifier: $0) as? EKReminder }
      guard
        let r = local
          ?? store.calendarItems(withExternalIdentifier: id).lazy.compactMap({ $0 as? EKReminder })
          .first ?? store.calendarItem(withIdentifier: id) as? EKReminder
      else {
        throw CalendarFailure.missing
      }
      r.isCompleted = done
      if done, let date { r.completionDate = date }
      try store.save(r, commit: true)
    }
  }
#endif
