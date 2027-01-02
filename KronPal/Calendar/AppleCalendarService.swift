import Foundation

#if os(macOS) || os(iOS)
  import CoreGraphics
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
        ).filter { !Self.isOff($0) }.map(Self.raw)
      }.value
      return (
        sources(.calendar),
        events.map(Self.appointment)
      )
    }
    private static func appointment(_ event: RawEvent) -> Appointment {
      Appointment(
        title: event.title, start: event.start,
        duration: Int(event.end.timeIntervalSince(event.start) / 60), allDay: event.allDay,
        externalID: event.id, calendarID: event.calendar,
        details: event.details == EventDetails() ? nil : event.details)
    }
    nonisolated private static func raw(_ event: EKEvent) -> RawEvent {
      func text(_ text: String?) -> String? { text?.isEmpty == false ? text : nil }
      let alarms = event.alarms ?? []
      let offsets = alarms.filter { $0.absoluteDate == nil }.map(\.relativeOffset)
      let alerts = offsets.filter { $0 <= 0 }.map(minutes).sorted()
      let late = offsets.filter { $0 > 0 }.map { Int($0 / 60) }.sorted()
      let dates = alarms.compactMap(\.absoluteDate).sorted()
      return RawEvent(
        title: event.title ?? "Event", id: event.calendarItemIdentifier, start: event.startDate,
        end: event.endDate, allDay: event.isAllDay, calendar: event.calendar?.calendarIdentifier,
        details: EventDetails(
          isFree: event.availability == .free ? true : nil,
          availability: availability(event),
          timeZone: event.isAllDay ? nil : event.timeZone?.identifier, location: text(event.location),
          notes: text(event.notes), link: event.url?.absoluteString, repeats: repeats(event),
          alerts: alerts.isEmpty ? nil : alerts,
          lateAlerts: late.isEmpty ? nil : late, alertDates: dates.isEmpty ? nil : dates, hasGuests: event.hasAttendees ? true : nil))
    }
    nonisolated private static func availability(_ event: EKEvent) -> EventAvailability? {
      switch event.availability {
      case .tentative: .tentative
      case .unavailable: .unavailable
      default: nil
      }
    }
    nonisolated private static func minutes(_ offset: TimeInterval) -> Int { Int(-offset / 60) }
    nonisolated private static func repeats(_ event: EKEvent) -> EventRepeat? {
      guard event.hasRecurrenceRules, let rule = event.recurrenceRules?.first else { return nil }
      let isPlain =
        event.recurrenceRules?.count == 1 && rule.recurrenceEnd == nil
        && (rule.daysOfTheWeek?.count ?? 0) <= (rule.frequency == .weekly ? 1 : 0)
        && [
          rule.daysOfTheMonth, rule.daysOfTheYear, rule.weeksOfTheYear, rule.monthsOfTheYear,
          rule.setPositions,
        ].allSatisfy { $0?.isEmpty != false }
      guard isPlain else { return .custom }
      return switch (rule.frequency, rule.interval) {
      case (.daily, 1): .day
      case (.weekly, 1): .week
      case (.weekly, 2): .twoWeeks
      case (.monthly, 1): .month
      case (.yearly, 1): .year
      default: .custom
      }
    }
    private static func rule(_ repeats: EventRepeat?) -> EKRecurrenceRule? {
      let (frequency, interval): (EKRecurrenceFrequency, Int)
      switch repeats {
      case .day: (frequency, interval) = (.daily, 1)
      case .week: (frequency, interval) = (.weekly, 1)
      case .twoWeeks: (frequency, interval) = (.weekly, 2)
      case .month: (frequency, interval) = (.monthly, 1)
      case .year: (frequency, interval) = (.yearly, 1)
      case .custom, nil: return nil
      }
      return EKRecurrenceRule(recurrenceWith: frequency, interval: interval, end: nil)
    }

    /// All times of a repeating event share one ID, so the start is needed as well.
    private func find(_ event: Appointment) throws -> EKEvent {
      let calendars = event.calendarID.flatMap(store.calendar(withIdentifier:)).map { [$0] }
      let predicate = store.predicateForEvents(
        withStart: event.start - 1, end: max(event.end, event.start + 60), calendars: calendars)
      guard
        let found = store.events(matching: predicate).first(where: {
          $0.calendarItemIdentifier == event.externalID
            && abs($0.startDate.timeIntervalSince(event.start)) < 1
        })
      else { throw CalendarFailure.changed }
      return found
    }
    func save(
    _ event: Appointment, from old: Appointment?, future: Bool, keepingNewer: Bool
  ) throws -> WrittenEvent {
      let target: EKEvent
      if let old {
        target = try find(old)
        // Someone may have been invited since.
        guard !target.hasAttendees else { throw CalendarFailure.changed }
      } else {
        target = EKEvent(eventStore: store)
      }
      let before = old == nil ? nil : Self.appointment(Self.raw(target))
      let goal =
        if let old, let before {
          try before.edited(from: old, to: event, keepingNewer: keepingNewer)
        } else { event }
      func differs<T: Equatable>(_ field: KeyPath<Appointment, T>) -> Bool {
        before.map { $0[keyPath: field] != goal[keyPath: field] } ?? true
      }
      if differs(\.calendarID) {
        guard let calendar = goal.calendarID.flatMap(store.calendar(withIdentifier:)) else {
          throw CalendarFailure.notSynced
        }
        target.calendar = calendar
      }
      if differs(\.title) { target.title = goal.title }
      let movesZone = differs(\.details?.timeZone)
      if differs(\.start) || differs(\.duration) || differs(\.allDay) || movesZone {
        target.isAllDay = goal.allDay
        // Before the times, so that they stay the same moments.
        if movesZone {
          target.timeZone = goal.details?.timeZone.flatMap(TimeZone.init(identifier:))
        }
        target.startDate = goal.start
        target.endDate = goal.end
      }
      if differs(\.details?.location) { target.location = goal.details?.location }
      if differs(\.details?.notes) { target.notes = goal.details?.notes }
      if differs(\.details?.link) { target.url = goal.details?.link.flatMap(URL.init(string:)) }
      if differs(\.details?.alerts) {
        // One by one, as there can be others that KronPal does not show.
        let (was, now) = (before?.details?.alerts ?? [], goal.details?.alerts ?? [])
        for alarm in target.alarms ?? []
        where alarm.absoluteDate == nil && alarm.relativeOffset <= 0 {
          let alert = Self.minutes(alarm.relativeOffset)
          if was.contains(alert), !now.contains(alert) { target.removeAlarm(alarm) }
        }
        for alert in now where !was.contains(alert) {
          target.addAlarm(EKAlarm(relativeOffset: -Double(alert) * 60))
        }
      }
      if old == nil {
        for late in goal.details?.lateAlerts ?? [] {
          target.addAlarm(EKAlarm(relativeOffset: Double(late) * 60))
        }
        for date in goal.details?.alertDates ?? [] {
          target.addAlarm(EKAlarm(absoluteDate: date))
        }
      }
      if differs(\.isFree) || differs(\.details?.availability),
        target.availability != .notSupported
      {
        target.availability =
          switch goal.details?.availability {
          case .tentative: .tentative
          case .unavailable: .unavailable
          case nil: goal.isFree ? .free : .busy
          }
      }
      let changesRule = differs(\.details?.repeats)
      if changesRule { target.recurrenceRules = Self.rule(goal.details?.repeats).map { [$0] } }
      do {
        try store.save(target, span: future || changesRule ? .futureEvents : .thisEvent, commit: true)
      } catch {
        // Otherwise the next save would try these changes again.
        target.reset()
        throw error
      }
      return WrittenEvent(before: before, after: Self.appointment(Self.raw(target)))
    }
    func delete(_ event: Appointment, future: Bool, keepingNewer: Bool) throws -> Appointment {
      let target = try find(event)
      guard !target.hasAttendees else { throw CalendarFailure.changed }
      let before = Self.appointment(Self.raw(target))
      if keepingNewer, !before.isSame(as: event) { throw CalendarFailure.edited }
      try store.remove(target, span: future ? .futureEvents : .thisEvent, commit: true)
      return before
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
            title: $0.title, deadline: $0.due.flatMap { Self.deadline($0) },
            done: $0.done, completed: $0.completed, touched: $0.modified ?? yearAgo, reminderID: keys[$0.id], listID: $0.list)
        }, keys, Set(reminders.filter(\.repeats).compactMap { keys[$0.id] })
      )
    }
    /// Reminders counts years in the Gregorian calendar, also on a Mac that uses another one.
    /// A reminder without a time is due on that day wherever the user is.
    nonisolated static func deadline(_ due: DateComponents, in zone: TimeZone = .current) -> Date? {
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = zone
      var due = due
      due.calendar = nil
      guard due.hour == nil else { return calendar.date(from: due) }
      due.timeZone = nil
      // Where the clocks change at midnight, the day begins later.
      due.hour = 12
      return calendar.date(from: due).map(calendar.startOfDay)
    }
    private func sources(_ kind: SyncKind) -> [SyncSource] {
      let standard = kind == .calendar ? store.defaultCalendarForNewEvents : nil
      return store.calendars(for: kind == .calendar ? .event : .reminder).map {
        SyncSource(
          id: $0.calendarIdentifier, kind: kind, title: $0.title,
          account: $0.source?.title ?? "Other", color: Self.rgb($0.cgColor),
          isWritable: kind == .calendar ? $0.allowsContentModifications : nil,
          isDefault: $0.calendarIdentifier == standard?.calendarIdentifier ? true : nil)
      }.sorted {
        ($0.account, $0.title.localizedLowercase) < ($1.account, $1.title.localizedLowercase)
      }
    }
    private static func rgb(_ color: CGColor?) -> Int {
      guard let space = CGColorSpace(name: CGColorSpace.sRGB),
        let parts = color?.converted(to: space, intent: .defaultIntent, options: nil)?.components,
        parts.count >= 3
      else { return 0x8e8e93 }
      return parts.prefix(3).reduce(0) {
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
