import Foundation

/// Stands in for Apple Calendar and Reminders in the demo, so everything about events can be tried
/// without touching real ones. Keeps its data in memory. Unlike `FakeCalendarService` it knows real
/// series: one time can be changed on its own, or all later ones together. What it refuses is the
/// same as in `AppleCalendarService`.
///
/// How Apple Calendar treats some rare cases is assumed: a split series keeps its exceptions unless
/// its time changes, and a time changed on its own gets a new ID.
final class DemoCalendarService: CalendarService {
  private struct ReadOnly: LocalizedError {
    var errorDescription: String? { "That calendar does not allow changes." }
  }
  private struct Series {
    /// The first time. How it repeats is in `rule`.
    var event: Appointment
    /// Nil for an event that happens once.
    var rule: EventRepeat?
    /// Repeats only before this.
    var end: Date?
    /// Times that were deleted or changed on their own.
    var skipped: Set<Date> = []
  }
  private let calendar: Calendar
  private var series: [Series] = []
  private var reminders: [WorkItem]
  private var created = 0
  private static let sources = [
    SyncSource(
      id: "demo-personal", kind: .calendar, title: "Personal", account: "iCloud", color: 0x1badf8,
      isWritable: true, isDefault: true),
    SyncSource(
      id: "demo-uni", kind: .calendar, title: "University timetable, winter term 2026/27",
      account: "iCloud", color: 0xff9500,
      isWritable: true),
    SyncSource(
      id: "demo-holidays", kind: .calendar, title: "Holidays", account: "Other", color: 0x63da38,
      isWritable: false),
    SyncSource(
      id: "demo-list", kind: .reminders, title: "Reminders", account: "iCloud", color: 0xff3b30),
  ]

  init(today: Date, calendar: Calendar = .current) {
    self.calendar = calendar
    func at(_ day: Int, _ minute: Int = 0) -> Date {
      calendar.date(
        byAdding: .minute, value: minute,
        to: calendar.date(byAdding: .day, value: day, to: calendar.startOfDay(for: today))!)!
    }
    reminders = [
      WorkItem(
        title: "Water the plants", deadline: at(1), touched: today, reminderID: "demo-plants",
        listID: "demo-list")
    ]
    func add(
      _ title: String, _ day: Int, _ minute: Int, _ length: Int, in source: String = "personal",
      allDay: Bool = false, _ details: EventDetails? = nil
    ) {
      series.append(
        Series(
          event: Appointment(
            title: title, start: at(day, minute), duration: length, allDay: allDay,
            externalID: newID(), calendarID: "demo-" + source, details: details),
          rule: details?.repeats))
    }
    // Invitations often come with a lot of text.
    add(
      "Team meeting", -1, 645, 105, in: "uni",
      EventDetails(
        location: "Building 4, third floor, room 3.021 (next to the library), Example Street 12, Berlin",
        notes: (1...12).map { "\($0). Agenda item with some background that takes more than a line." }
          .joined(separator: "\n") + "\nhttps://zoom.us/j/1234567890?pwd=abcdefghijklmnopqrstuvwxyz",
        alerts: [10080]))
    add("Climbing", -15, 1080, 60, EventDetails(location: "Boulder hall", repeats: .week, alerts: [30]))
    add("Dentist appointment", 0, 645, 60, EventDetails(location: "Main Street 5", alerts: [60]))
    add(
      "Call with Emily", 0, 960, 60,
      EventDetails(
        location: "https://meet.google.com/abc-defg-hij",
        notes: "Compare the t-test summaries.\nAsk about question 4.\nPlan the next mock exam."))
    add("Statistics lecture", -12, 600, 90, in: "uni", EventDetails(repeats: .week))
    add("Stand-up", 1, 1020, 15, in: "uni")
    add("Study group", 1, 1080, 90, in: "uni", EventDetails(notes: "Library", hasGuests: true))
    add("Visit from Anna", 1, 0, 2 * 1440 - 1, allDay: true)
    add("Christmas Eve", 2, 0, 1439, in: "holidays", allDay: true)
    add("Christmas Day", 3, 0, 1439, in: "holidays", allDay: true)
    add("Train home", 5, 1020, 80)
  }
  private func newID() -> String {
    created += 1
    return "demo-\(created)"
  }

  func authorized(_ kind: SyncKind) -> Bool { true }
  func events(from: Date, to: Date) async throws -> ([SyncSource], [Appointment]) {
    // As with Apple Calendar, the answer takes a moment.
    try? await Task.sleep(for: .milliseconds(150))
    return (
      Self.sources.filter { $0.kind == .calendar },
      series.flatMap { times($0, until: to) }.filter { $0.end > from }.sorted { $0.start < $1.start }
    )
  }
  private func times(_ series: Series, until limit: Date) -> [Appointment] {
    let event = series.event
    let (unit, count): (Calendar.Component, Int)
    switch series.rule {
    case .day: (unit, count) = (.day, 1)
    case .week: (unit, count) = (.day, 7)
    case .twoWeeks: (unit, count) = (.day, 14)
    case .month: (unit, count) = (.month, 1)
    case .year: (unit, count) = (.year, 1)
    case .custom, nil: return event.start < limit ? [event] : []
    }
    let days = calendar.dateComponents([.day], from: event.start, to: event.end + 60).day ?? 1
    var result: [Appointment] = []
    var n = 0
    while let start = calendar.date(byAdding: unit, value: n * count, to: event.start),
      start < min(limit, series.end ?? limit)
    {
      n += 1
      // There is no February 30, so nothing happens in that month.
      let exists =
        unit == .day
        || calendar.component(.day, from: start) == calendar.component(.day, from: event.start)
      guard exists, !series.skipped.contains(start) else { continue }
      var copy = event
      copy.start = start
      if event.allDay {
        // Days are shorter or longer when the clocks change.
        let end = calendar.date(byAdding: .day, value: max(1, days), to: start)!
        copy.duration = Int(end.timeIntervalSince(start) / 60) - 1
      }
      copy.setRepeats(series.end == nil ? series.rule : .custom)
      result.append(copy)
    }
    return result
  }
  private func find(_ event: Appointment) throws -> (Int, Appointment) {
    for (i, one) in series.enumerated()
    where one.event.externalID == event.externalID
      && (event.calendarID == nil || one.event.calendarID == event.calendarID)
    {
      if let time = times(one, until: event.start + 1).last,
        abs(time.start.timeIntervalSince(event.start)) < 1
      {
        return (i, time)
      }
    }
    throw CalendarFailure.changed
  }
  private func checkWritable(_ id: String?) throws {
    guard let source = Self.sources.first(where: { $0.id == id && $0.kind == .calendar }) else {
      throw CalendarFailure.notSynced
    }
    guard source.isWritable == true else { throw ReadOnly() }
  }
  /// Takes one time out of its series, or that one and all later ones.
  private func remove(_ i: Int, _ time: Appointment, future: Bool) {
    if series[i].rule == nil || future && time.start == series[i].event.start {
      series.remove(at: i)
    } else if future {
      series[i].end = time.start
    } else {
      series[i].skipped.insert(time.start)
    }
  }

  func save(
    _ event: Appointment, from old: Appointment?, future: Bool, keepingNewer: Bool
  ) throws -> WrittenEvent {
    guard let old else {
      try checkWritable(event.calendarID)
      var event = event
      event.externalID = newID()
      // Apple Calendar cannot be told about a custom rule.
      let rule = event.details?.repeats == .custom ? nil : event.details?.repeats
      event.setRepeats(rule)
      series.append(Series(event: event, rule: rule))
      return WrittenEvent(after: event)
    }
    let (i, before) = try find(old)
    guard before.details?.hasGuests != true else { throw CalendarFailure.changed }
    var after = try before.edited(from: old, to: event, keepingNewer: keepingNewer)
    try checkWritable(before.calendarID)
    try checkWritable(after.calendarID)

    let was = series[i]
    let changesRule = after.details?.repeats != before.details?.repeats
    let future = future || changesRule
    var now = Series(event: after)
    if was.rule == nil || future {
      now.rule = changesRule ? after.details?.repeats : was.rule
      if now.rule == .custom { now.rule = nil }
      if !changesRule { now.end = was.end }
      if !changesRule, after.start == before.start {
        now.skipped = was.skipped.filter { $0 > before.start }
      }
      // The whole series stays the same event, the later part of one becomes another.
      if before.start != was.event.start { now.event.externalID = newID() }
    } else {
      now.event.externalID = newID()
    }
    after = now.event
    after.setRepeats(now.end == nil || now.rule == nil ? now.rule : .custom)
    now.event = after
    remove(i, before, future: future)
    series.append(now)
    return WrittenEvent(before: before, after: after)
  }
  func delete(_ event: Appointment, future: Bool, keepingNewer: Bool) throws -> Appointment {
    let (i, before) = try find(event)
    guard before.details?.hasGuests != true else { throw CalendarFailure.changed }
    if keepingNewer, !before.isSame(as: event) { throw CalendarFailure.edited }
    try checkWritable(before.calendarID)
    remove(i, before, future: future)
    return before
  }

  func reminders() async throws -> ([SyncSource], [WorkItem], [String: String], Set<String>) {
    let ids = reminders.compactMap(\.reminderID)
    return (
      Self.sources.filter { $0.kind == .reminders }, reminders,
      Dictionary(uniqueKeysWithValues: ids.map { ($0, $0) }), []
    )
  }
  func setCompleted(_ id: String, local: String?, _ done: Bool, at date: Date?) throws {
    guard let i = reminders.firstIndex(where: { $0.reminderID == id }) else {
      throw CalendarFailure.missing
    }
    reminders[i].setDone(done, at: date)
  }
}

extension Appointment {
  fileprivate mutating func setRepeats(_ repeats: EventRepeat?) {
    var new = details ?? EventDetails()
    new.repeats = repeats
    details = new == EventDetails() ? nil : new
  }
}

extension Store {
  /// The demo with its own calendar, in place of the fixed events.
  static func demoWithCalendar(over: Bool = false) -> Store {
    let store = demo(over: over, service: DemoCalendarService(today: demoTime))
    store.data.events.removeAll { $0.kind == .event }
    store.data.sync.enabled = [.calendar, .reminders]
    return store
  }
}
