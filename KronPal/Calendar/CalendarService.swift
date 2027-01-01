import Foundation

/// An event just before and after a change. Nil where it does not exist.
nonisolated struct WrittenEvent {
  var before: Appointment?
  var after: Appointment?
}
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
  /// Creates an event, or writes what differs from the old one. The rest
  /// keeps what it has in Apple Calendar by now, see `edited`.
  /// `future` also changes all later ones of a repeating event.
  func save(
    _ event: Appointment, from old: Appointment?, future: Bool, keepingNewer: Bool
  ) throws -> WrittenEvent
  /// Returns the event as it was. With `keepingNewer`, one that was changed since stays.
  func delete(_ event: Appointment, future: Bool, keepingNewer: Bool) throws -> Appointment
}
enum CalendarFailure: LocalizedError {
  case denied(SyncKind)
  case missing, unavailable
  /// The event is not there any more, or at another time.
  case changed
  /// Undo would throw away newer changes.
  case edited
  case notSynced
  /// Completed or reopened here, but not in Apple Reminders yet.
  case unsent(String)
  var errorDescription: String? {
    switch self {
    case .denied(let kind):
      "KronPal has no access to \(kind == .calendar ? "Calendar" : "Reminders"). Allow it in System Settings under Privacy & Security, then try again."
    case .missing: "The linked reminder could not be found."
    case .unsent(let title):
      "“\(title)” could not be updated in Apple Reminders. KronPal keeps your change and tries again."
    case .changed: "The event was changed in Apple Calendar in the meantime. Please try again."
    case .edited: "The event was changed in Apple Calendar since, so it stays."
    case .notSynced: "This calendar is not synced any more. Turn it on in Settings first."
    case .unavailable: "Reminders could not be read. Nothing was changed. Please try again."
    }
  }
}
