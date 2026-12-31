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
  private(set) var allDay = false
  /// How many days an all-day event has. Not in minutes, as days can be shorter or longer.
  private(set) var days = 1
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
    days = Self.days(event)
    calendarID = event.calendarID
    location = event.details?.location ?? ""
    notes = event.details?.notes ?? ""
    repeats = event.details?.repeats
    alert = event.details?.alerts?.first
  }

  /// The same edit for the event as it is by now. A new event if that is gone.
  func renewed(in store: Store) -> EventDraft {
    guard let original else { return self }
    let edited = applied(store.calendar)
    if let now = store.latest(original),
      let merged = try? now.edited(from: original, to: edited, keepingNewer: false)
    {
      var draft = EventDraft(merged)
      draft.original = now
      return draft
    }
    // It is only hidden, and comes back when its calendar is turned on.
    guard store.data.sync.includes(.calendar, original.calendarID) else { return self }
    var draft = self
    draft.original = nil
    draft.title = edited.title
    // The others of a series are still there, so this must not start a second one.
    if original.details?.repeats != nil { draft.repeats = nil }
    if !store.writableCalendars.contains(where: { $0.id == calendarID }) {
      draft.calendarID = store.defaultCalendar?.id
    }
    return draft
  }

  private static func days(_ event: Appointment) -> Int {
    max(1, Int((Double(event.duration) / 1440).rounded()))
  }

  /// A new event with notes but no title gets a neutral one, as with tasks.
  var name: String {
    let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty && original == nil && !notes.isEmpty ? "Untitled event" : name
  }
  var end: Date { start.adding(minutes: length) }
  /// The end as people say it. An all-day event includes its last day, and midnight belongs to the
  /// day before.
  func lastDay(_ calendar: Calendar) -> Date {
    let first = calendar.startOfDay(for: start)
    return allDay
      ? calendar.date(byAdding: .day, value: days - 1, to: first)!
      : max(first, calendar.startOfDay(for: end - 1))
  }
  mutating func setEnd(_ date: Date, calendar: Calendar) {
    if allDay {
      days = dayCount(until: date, calendar)
    } else {
      length = max(1, Int(date.timeIntervalSince(start) / 60))
    }
  }
  private func dayCount(until date: Date, _ calendar: Calendar) -> Int {
    let (first, last) = (calendar.startOfDay(for: start), calendar.startOfDay(for: date))
    return max(0, calendar.dateComponents([.day], from: first, to: last).day ?? 0) + 1
  }
  mutating func setAllDay(_ on: Bool, in store: Store) {
    guard on != allDay else { return }
    if on { days = dayCount(until: lastDay(store.calendar), store.calendar) }
    allDay = on
    // It has no time to go back to.
    if !on, original?.allDay == true, start == store.day(0, from: start) {
      start = store.calendar.date(byAdding: .minute, value: store.data.openMinute, to: start)!
      length = 60
    }
  }

  func applied(_ calendar: Calendar) -> Appointment {
    var event = original ?? Appointment(title: "", start: start, duration: length)
    // Spaces around a title from elsewhere are not an edit.
    if !name.isEmpty, title != original?.title { event.title = name }
    event.calendarID = calendarID
    let isSameTime = original.map {
      $0.start == start && $0.allDay == allDay
        && (allDay ? Self.days($0) == days : $0.duration == length)
    }
    if isSameTime != true {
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
    if original?.allDay != allDay {
      details.timeZone = allDay ? nil : calendar.timeZone.identifier
    }
    if location != details.location ?? "" { details.location = location.isEmpty ? nil : location }
    if notes != details.notes ?? "" { details.notes = notes.isEmpty ? nil : notes }
    details.repeats = repeats
    // Only the one that is shown. There can be more.
    if alert != details.alerts?.first {
      let all = [alert].compactMap { $0 } + (details.alerts ?? []).dropFirst()
      details.alerts = all.isEmpty ? nil : all.sorted()
    }
    event.details = details == EventDetails() ? nil : details
    return event
  }
}

/// An edit that could not be saved. It is kept until the user goes on with it or drops it.
struct UnsavedEvent: Identifiable {
  let id = UUID()
  let draft: EventDraft
  var title: String { draft.name.isEmpty ? draft.original?.title ?? "" : draft.name }
}

/// One change to an event in Apple Calendar.
struct EventChange: Equatable {
  /// Nil for a new event.
  var before: Appointment?
  /// Nil for a deleted one.
  var after: Appointment?
  /// Whether this is what makes the event repeat. All other changes leave the rule alone, as one
  /// time of a series must never start a series of its own.
  var setsRepeat = false

  init(before: Appointment? = nil, after: Appointment? = nil) {
    (self.before, self.after) = (before, after)
    setsRepeat = after?.details?.repeats != nil && before?.details?.repeats == nil
  }

  /// Later times may have been edited in Apple Calendar since, which cannot be checked reliably.
  var endsSeriesOnUndo: Bool { setsRepeat && after?.details?.repeats != nil }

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
  /// The same each time it is loaded. IDs are made from it, so it must never change.
  var stableName: String {
    "event:\(calendarID ?? ""):\(externalID ?? ""):\(DateFormat.milliseconds(start))"
  }
  /// Every time of a repeating event has its own ID.
  func identified(_ copy: Int = 1) -> Appointment {
    var event = self
    event.id = UUID(stable: "\(stableName):\(copy)")
    return event
  }
  /// What an edit makes of the event as it is in Apple Calendar by now. Fields the edit left alone
  /// stay as they are there. With `keepingNewer`, so do those that were changed there since.
  func edited(from old: Appointment, to new: Appointment, keepingNewer: Bool) throws -> Appointment
  {
    var event = self
    func take<T: Equatable>(_ field: WritableKeyPath<Appointment, T>) {
      guard old[keyPath: field] != new[keyPath: field] else { return }
      if keepingNewer, self[keyPath: field] != old[keyPath: field] { return }
      event[keyPath: field] = new[keyPath: field]
    }
    take(\.title)
    take(\.calendarID)
    if (old.start, old.duration, old.allDay) != (new.start, new.duration, new.allDay) {
      // A time of day means nothing for an event that lasts all day by now, and the other way round.
      guard allDay == old.allDay else { throw CalendarFailure.changed }
      take(\.start)
      if old.allDay != new.allDay {
        // This replaces the whole time, so a newer one would be lost.
        guard (start, duration) == (old.start, old.duration) else { throw CalendarFailure.changed }
        (event.start, event.duration, event.allDay) = (new.start, new.duration, new.allDay)
      } else {
        take(\.duration)
      }
    }
    var details = details ?? EventDetails()
    let (was, now) = (old.details ?? EventDetails(), new.details ?? EventDetails())
    func take<T: Equatable>(_ field: WritableKeyPath<EventDetails, T>) {
      guard was[keyPath: field] != now[keyPath: field] else { return }
      if keepingNewer, details[keyPath: field] != was[keyPath: field] { return }
      details[keyPath: field] = now[keyPath: field]
    }
    take(\.isFree)
    take(\.availability)
    take(\.timeZone)
    take(\.location)
    take(\.notes)
    take(\.link)
    // A new rule replaces the old one for the whole series, so it must be the one the user saw.
    if !keepingNewer, was.repeats != now.repeats, details.repeats != was.repeats {
      throw CalendarFailure.changed
    }
    take(\.repeats)
    let (gone, added) = (
      (was.alerts ?? []).filter { now.alerts?.contains($0) != true },
      (now.alerts ?? []).filter { was.alerts?.contains($0) != true }
    )
    let alerts = Set(details.alerts ?? []).subtracting(gone).union(added).sorted()
    if !gone.isEmpty || !added.isEmpty { details.alerts = alerts.isEmpty ? nil : alerts }
    event.details = details == EventDetails() ? nil : details
    return event
  }
  /// The same apart from the ID KronPal gives it.
  func isSame(as other: Appointment) -> Bool {
    var copy = other
    copy.id = id
    return copy == self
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

  /// The event as it is by now. It can have another time, and so another ID here.
  func latest(_ old: Appointment) -> Appointment? {
    if let same = event(old.id) { return same }
    let moved = data.events.filter { $0.externalID != nil && $0.externalID == old.externalID }
    // All times of a repeating event share one ID, so any of them could be meant.
    return moved.count == 1 && old.details?.repeats == nil ? moved[0] : nil
  }

  /// Saves what was edited. Asks first which ones are meant when the event repeats.
  /// Returns the event as it is now, unless nothing was saved yet. When saving fails, now or after
  /// the answer, the draft goes to `unsavedEvents`.
  @discardableResult func save(_ draft: EventDraft) -> Appointment? {
    let event = draft.applied(calendar)
    if draft.original == nil, draft.name.isEmpty { return nil }
    guard event != draft.original else { return event }
    return request(EventChange(before: draft.original, after: event), from: draft)
  }
  /// The user goes on with it or does not want it any more.
  func dropUnsaved(_ id: UUID) {
    unsavedEvents.removeAll { $0.id == id }
    errorMessage = nil
  }
  /// Returns the event with its new time.
  @discardableResult func move(_ event: Appointment, to start: Date, length: Int) -> Appointment? {
    var draft = EventDraft(event)
    (draft.start, draft.length) = (start, length)
    let moved = draft.applied(calendar)
    // Nothing was typed, so there is no draft to keep.
    return moved == event ? event : request(EventChange(before: event, after: moved))
  }
  func delete(_ event: Appointment) { request(EventChange(before: event)) }
  @discardableResult private func request(_ change: EventChange, from draft: EventDraft? = nil)
    -> Appointment?
  {
    guard change.before?.details?.repeats == nil else {
      eventQuestion = change
      questionDraft = draft
      return nil
    }
    return perform(change, from: draft)
  }
  /// The answer to which times of a repeating event to change.
  func answerEventQuestion(future: Bool) {
    guard let change = eventQuestion else { return }
    eventQuestion = nil
    perform(change, from: questionDraft, future: future)
  }
  /// The user agreed to remove the later times of a repeating event.
  func confirmSeriesUndo() {
    guard let change = seriesUndo else { return }
    seriesUndo = nil
    if history.undo.last?.event == change { undo(agreed: true) }
  }
  @discardableResult private func perform(
    _ change: EventChange, from draft: EventDraft?, future: Bool = false
  ) -> Appointment? {
    guard case .success(let written) = write(change, future: future) else {
      if let draft { unsavedEvents.append(UnsavedEvent(draft: draft)) }
      return nil
    }
    let event = written.after
    // All future ones cannot be brought back exactly. It was asked for that.
    guard !future else { return event }
    // With the event as it really was, so undo only takes back what was changed here.
    var step = change
    (step.before, step.after) = (written.before, event)
    record(.init(name: change.name, event: step))
    return event
  }

  /// Changes Apple Calendar, then shows the result without waiting for it to be loaded again.
  /// Returns the event just before and after.
  /// With `keepingNewer`, changes made in Apple Calendar since win.
  private func write(_ change: EventChange, future: Bool, keepingNewer: Bool = false)
    -> Result<WrittenEvent, Error>
  {
    writes[.calendar, default: 0] += 1
    do {
      for event in [change.before, change.after].compactMap({ $0 })
      where !data.sync.includes(.calendar, event.calendarID) {
        throw CalendarFailure.notSynced
      }
      // Otherwise it would look as if the event was gone.
      guard service.authorized(.calendar) else { throw CalendarFailure.denied(.calendar) }
      var written = WrittenEvent()
      if let after = change.after {
        written = try service.save(
          after, from: change.before, future: future, keepingNewer: keepingNewer)
      } else if let before = change.before {
        written.before = try service.delete(
          before, future: future, keepingNewer: keepingNewer)
      }
      written.before = written.before?.identified()
      written.after = written.after?.identified()
      let event = written.after
      var copy = data
      copy.events.removeAll { $0.id == change.before?.id || $0.id == event?.id }
      if let event { copy.events.append(event) }
      data = copy
      // Others of a repeating event changed as well.
      let repeats = (change.before ?? change.after)?.details?.repeats ?? event?.details?.repeats
      if future || repeats != nil { Task { await loadEvents() } }
      return .success(written)
    } catch {
      errorMessage = error.localizedDescription
      Task { await loadEvents() }
      return .failure(error)
    }
  }

  enum Swap {
    /// The step with the events as they are now.
    case done(EventChange)
    /// The event is gone or was moved elsewhere, so this can never work.
    case impossible
    /// It may work later.
    case failed
  }
  /// Reverses or repeats a change.
  func swap(_ change: EventChange, undoing: Bool) -> Swap {
    let from = undoing ? change.after : change.before
    var to = undoing ? change.before : change.after
    // One time of a series comes back on its own, as the others are still there.
    if !change.setsRepeat, to != nil {
      var details = to?.details ?? EventDetails()
      details.repeats = from?.details?.repeats
      to?.details = details == EventDetails() ? nil : details
    }
    let isSeries = change.setsRepeat && from?.details?.repeats != nil
    let written: WrittenEvent
    switch write(EventChange(before: from, after: to), future: isSeries, keepingNewer: true) {
    case .success(let result): written = result
    case .failure(CalendarFailure.changed), .failure(CalendarFailure.edited): return .impossible
    case .failure: return .failed
    }
    // Everything it would take back was changed in Apple Calendar since.
    if let before = written.before, written.after == before { return .impossible }
    // An event that comes back is a new one for Apple Calendar.
    if from == nil, let to, let event = written.after {
      Self.follow(&history.undo, \.after, \.before, from: to, to: event)
      Self.follow(&history.redo, \.before, \.after, from: to, to: event)
    }
    var next = change
    (next.before, next.after) =
      undoing ? (written.after, written.before) : (written.before, written.after)
    return .done(next)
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
      // One time of a series that came back is not the series.
      if event.details?.repeats != nil, new.details?.repeats == nil { return }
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
