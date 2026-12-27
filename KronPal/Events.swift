import Foundation

/// How often an event comes back. Apple Calendar knows more ways, which KronPal leaves as they are.
nonisolated enum EventRepeat: String, Codable, CaseIterable {
  case day, week, twoWeeks, month, year, custom
  static let choices: [EventRepeat] = [.day, .week, .twoWeeks, .month, .year]
  var name: String {
    switch self {
    case .day: "Every day"
    case .week: "Every week"
    case .twoWeeks: "Every 2 weeks"
    case .month: "Every month"
    case .year: "Every year"
    case .custom: "Custom"
    }
  }
}

/// Editable copy of an event. Nothing reaches Apple Calendar until it is saved.
struct EventDraft: Equatable {
  /// The event as it was when editing began. Nil for a new one.
  private(set) var original: Appointment?
  var title = ""
  var start: Date
  /// Minutes. Kept for all-day events too, so that turning that off again brings the time back.
  var length: Int
  var allDay = false
  var calendarID: String?
  var location = ""
  var notes = ""
  var repeats: EventRepeat?
  /// Minutes before the start. Nil for none.
  var alert: Int?

  init(start: Date, length: Int = 60, in store: Store) {
    self.start = start
    self.length = length
    calendarID = store.defaultCalendar?.id
  }
  init(_ event: Appointment) {
    original = event
    title = event.title
    start = event.start
    length = event.duration
    allDay = event.allDay
    calendarID = event.calendarID
    location = event.details?.location ?? ""
    notes = event.details?.notes ?? ""
    repeats = event.details?.repeats
    alert = event.details?.alerts?.first
  }

  var name: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
  var end: Date { start.addingTimeInterval(Double(length) * 60) }
  /// The end as people say it. An all-day event includes its last day, and midnight belongs to the
  /// day before.
  func lastDay(_ calendar: Calendar) -> Date {
    max(calendar.startOfDay(for: start), calendar.startOfDay(for: end - 1))
  }
  mutating func setEnd(_ date: Date, calendar: Calendar) {
    var end = date
    if allDay {
      end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date))! - 60
    }
    length = max(1, Int(end.timeIntervalSince(start) / 60))
  }
  mutating func setAllDay(_ on: Bool, in store: Store) {
    allDay = on
    // It has no time to go back to.
    if !on, let original, original.allDay, start == original.start {
      start = store.calendar.date(byAdding: .minute, value: store.data.openMinute, to: start)!
      length = 60
    }
  }

  func applied(_ calendar: Calendar) -> Appointment {
    var event = original ?? Appointment(title: "", start: start, duration: length)
    if !name.isEmpty { event.title = name }
    event.calendarID = calendarID
    if original.map({ ($0.start, $0.duration, $0.allDay) == (start, length, allDay) }) != true {
      event.allDay = allDay
      event.start = start
      event.duration = length
      if allDay {
        event.start = calendar.startOfDay(for: start)
        let end = calendar.date(byAdding: .day, value: 1, to: lastDay(calendar))!
        event.duration = Int(end.timeIntervalSince(event.start) / 60) - 1
      }
    }
    var details = event.details ?? EventDetails()
    if location != details.location ?? "" { details.location = location.isEmpty ? nil : location }
    if notes != details.notes ?? "" { details.notes = notes.isEmpty ? nil : notes }
    details.repeats = repeats
    if alert != details.alerts?.first { details.alerts = alert.map { [$0] } }
    event.details = details == EventDetails() ? nil : details
    return event
  }
}

/// One change to an event in Apple Calendar.
struct EventChange: Equatable {
  /// Nil for a new event.
  var before: Appointment?
  /// Nil for a deleted one.
  var after: Appointment?

  var name: String {
    guard let before else { return "New Event" }
    guard let after else { return "Delete Event" }
    var moved = before
    (moved.start, moved.duration) = (after.start, after.duration)
    guard moved == after else { return "Edit Event" }
    return before.duration == after.duration ? "Move Event" : "Resize Event"
  }
}

nonisolated extension Appointment {
  /// The same each time it is loaded. Every time of a repeating event has its own.
  func identified(_ copy: Int = 1) -> Appointment {
    var event = self
    event.id = UUID(
      stable: "event:\(calendarID ?? ""):\(externalID ?? ""):"
        + "\(DateFormat.milliseconds(start)):\(copy)")
    return event
  }
  /// The first link to a video call.
  var call: URL? {
    let hosts = [
      "zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com", "webex.com",
      "whereby.com", "meet.jit.si", "facetime.apple.com",
    ]
    return links.first { link in
      guard let host = link.host()?.lowercased() else { return false }
      return hosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }
  }
  /// Web links in the event, the one in its own field first.
  var links: [URL] {
    let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    return [details?.link, details?.location, details?.notes].compactMap { $0 }.flatMap { text in
      detector?.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap(\.url)
        ?? []
    }.filter { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
  }
}

extension Store {
  func event(_ id: UUID?) -> Appointment? { id.flatMap { id in data.events.first { $0.id == id } } }
  /// The calendars new events can go to.
  var writableCalendars: [SyncSource] {
    sources(.calendar).filter { $0.isWritable == true && data.sync.includes(.calendar, $0.id) }
  }
  var defaultCalendar: SyncSource? {
    writableCalendars.first { $0.isDefault == true } ?? writableCalendars.first
  }
  /// Events with guests stay in Apple Calendar, as a change there also sends out invitations.
  func canEdit(_ event: Appointment) -> Bool {
    event.externalID != nil && event.details?.hasGuests != true
      && source(event.calendarID)?.isWritable == true
      && data.sync.includes(.calendar, event.calendarID)
  }

  /// Saves what was edited. Asks first which ones are meant when the event repeats.
  /// Returns the event as it is now, unless nothing was saved yet.
  @discardableResult func save(_ draft: EventDraft) -> Appointment? {
    let event = draft.applied(calendar)
    if draft.original == nil, draft.name.isEmpty { return nil }
    guard event != draft.original else { return event }
    return request(EventChange(before: draft.original, after: event))
  }
  /// Returns the event with its new time.
  @discardableResult func move(_ event: Appointment, to start: Date, length: Int) -> Appointment? {
    var draft = EventDraft(event)
    (draft.start, draft.length) = (start, length)
    return save(draft)
  }
  func delete(_ event: Appointment) { request(EventChange(before: event)) }
  @discardableResult private func request(_ change: EventChange) -> Appointment? {
    guard change.before?.details?.repeats == nil else {
      eventQuestion = change
      return nil
    }
    return perform(change)
  }
  /// The answer to which times of a repeating event to change.
  func answerEventQuestion(future: Bool) {
    guard let change = eventQuestion else { return }
    eventQuestion = nil
    perform(change, future: future)
  }
  @discardableResult private func perform(_ change: EventChange, future: Bool = false)
    -> Appointment?
  {
    guard case .success(let event) = write(change, future: future) else { return nil }
    // All future ones cannot be brought back exactly. It was asked for that.
    guard !future else { return event }
    history.undo.append(
      .init(
        name: change.name, before: [], after: [],
        event: EventChange(before: change.before, after: event)))
    if history.undo.count > 100 { history.undo.removeFirst() }
    history.redo = []
    return event
  }

  /// Changes Apple Calendar, then shows the result without waiting for it to be loaded again.
  private func write(_ change: EventChange, future: Bool) -> Result<Appointment?, Error> {
    writes[.calendar, default: 0] += 1
    do {
      for event in [change.before, change.after].compactMap({ $0 })
      where !data.sync.includes(.calendar, event.calendarID) {
        throw CalendarFailure.notSynced
      }
      var event: Appointment?
      if let after = change.after {
        event = try service.save(after, from: change.before, future: future).identified()
      } else if let before = change.before {
        try service.delete(before, future: future)
      }
      var copy = data
      copy.events.removeAll { $0.id == change.before?.id || $0.id == event?.id }
      if let event { copy.events.append(event) }
      data = copy
      // Others of a repeating event changed as well.
      let repeats = (change.before ?? change.after)?.details?.repeats ?? event?.details?.repeats
      if future || repeats != nil { reloadEvents() }
      return .success(event)
    } catch {
      errorMessage = error.localizedDescription
      reloadEvents()
      return .failure(error)
    }
  }
  /// Keeps an error on screen, unlike a normal refresh.
  private func reloadEvents() {
    Task { if let error = await loadEvents() { errorMessage = error.localizedDescription } }
  }

  /// Reverses or repeats a change. Returns it with the events as they are now, or nil if that was
  /// not possible.
  func swap(_ change: EventChange, undoing: Bool) -> EventChange? {
    let (from, to) = undoing ? (change.after, change.before) : (change.before, change.after)
    // One that did not repeat before was the start of all the others.
    let isSeries = from?.details?.repeats != nil && to?.details?.repeats == nil
    let wasSingle = undoing ? change.before?.details?.repeats == nil : true
    guard
      case .success(let event) = write(
        EventChange(before: from, after: to), future: isSeries && wasSingle)
    else { return nil }
    // An event that comes back is a new one for Apple Calendar.
    if from == nil, let to, let event {
      Self.follow(&history.undo, \.after, \.before, from: to, to: event)
      Self.follow(&history.redo, \.before, \.after, from: to, to: event)
    }
    return undoing
      ? EventChange(before: event, after: change.after)
      : EventChange(before: change.before, after: event)
  }
  /// Lets earlier or later steps of the same event find it under its new ID. `near` is the side of
  /// a step that comes first on the way.
  private static func follow(
    _ steps: inout [UndoHistory.Step], _ near: WritableKeyPath<EventChange, Appointment?>,
    _ far: WritableKeyPath<EventChange, Appointment?>, from old: Appointment, to new: Appointment
  ) {
    var start = old.start
    for i in steps.indices.reversed() {
      guard var change = steps[i].event, let event = change[keyPath: near],
        event.externalID == old.externalID, event.start == start
      else { continue }
      func renamed(_ event: Appointment?) -> Appointment? {
        guard var event else { return nil }
        event.externalID = new.externalID
        return event.identified()
      }
      change[keyPath: near] = renamed(event)
      if let other = change[keyPath: far] { start = other.start }
      change[keyPath: far] = renamed(change[keyPath: far])
      steps[i].event = change
    }
  }
}
