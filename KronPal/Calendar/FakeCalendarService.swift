import Foundation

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
    if denied.contains(.reminders) { throw CalendarFailure.missing }
    completedLocalID = local
    completions[id] = done
    completionDates[id] = date
  }
  private(set) var futureChanges = 0
  private var created = 0
  private func index(_ event: Appointment) throws -> Int {
    guard
      let i = events.firstIndex(where: {
        $0.externalID == event.externalID && $0.start == event.start
      })
    else { throw CalendarFailure.changed }
    return i
  }
  func save(
    _ event: Appointment, from old: Appointment?, future: Bool, keepingNewer: Bool
  ) throws -> WrittenEvent {
    if let failure { throw failure }
    if future { futureChanges += 1 }
    var event = event
    if let old {
      let i = try index(old)
      let before = events[i]
      var after = try before.edited(from: old, to: event, keepingNewer: keepingNewer)
      // It is not part of its series any more.
      if !future, before.details?.repeats != nil { after.details?.repeats = nil }
      if after.details == EventDetails() { after.details = nil }
      events[i] = after
      return WrittenEvent(before: before, after: after)
    }
    created += 1
    event.externalID = "created-\(created)"
    events.append(event)
    return WrittenEvent(after: event)
  }
  func delete(_ event: Appointment, future: Bool, keepingNewer: Bool) throws -> Appointment {
    if let failure { throw failure }
    let i = try index(event)
    if keepingNewer, !events[i].isSame(as: event) { throw CalendarFailure.edited }
    if future { futureChanges += 1 }
    return events.remove(at: i)
  }
}
