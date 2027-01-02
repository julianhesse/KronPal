import Foundation
import UserNotifications

/// Notifications with buttons. They replace the alarm of the Mac, which only rings while it is open.
nonisolated enum NoticeKind: String {
  case timeUp = "time-up"
  case leave
  enum Button: String { case more, snooze, done, pause }

  static var categories: Set<UNNotificationCategory> {
    func button(_ id: Button, _ title: String, _ icon: String) -> UNNotificationAction {
      UNNotificationAction(
        identifier: id.rawValue, title: title, icon: UNNotificationActionIcon(systemImageName: icon))
    }
    return [
      UNNotificationCategory(
        identifier: timeUp.rawValue,
        actions: [
          button(.done, "Done", "checkmark"), button(.more, "+5m", "plus"),
          button(.snooze, "Snooze", "zzz"),
        ], intentIdentifiers: []),
      UNNotificationCategory(
        identifier: leave.rawValue, actions: [button(.pause, "Pause timer", "pause")],
        intentIdentifiers: []),
    ]
  }
}

extension Store {
  /// Everything the Mac notifies about, the end of the timer, and when to leave. Only the device that
  /// runs the timer tells about its end, as the iPhone already passes its notifications on to the
  /// watch. For the same reason the watch leaves the rest to the iPhone.
  var mobileNotices: [Notice] {
    var result: [Notice] = []
    if data.alarms, ownsTimer, let task = current {
      let alarm = Alarm(taskID: task.id, reason: .timeUp(planned: planned))
      let silent = alarmMemory.silent[alarm]
      if let end = timerEnd, silent != .distantFuture {
        let date = max(end, silent ?? end)
        if date > now {
          result.append(
            Notice(
              id: "time-up", title: "Time is up", body: task.title, date: date,
              category: NoticeKind.timeUp.rawValue, subject: timerID))
        }
      }
    }
    #if os(iOS)
      let leaving = leaveNotices
      // One notification is enough for the same event at the same time.
      result += leaving + notices.filter { notice in
        !leaving.contains { leave in
          leave.subject.map { "event:" + $0.uuidString } == notice.id
            && abs(leave.date.timeIntervalSince(notice.date)) < 60
        }
      }
    #endif
    return Array(result.sorted { ($0.date, $0.id) < ($1.date, $1.id) }.prefix(Self.noticeLimit))
  }
  /// One for each event with a way to it, in the next days.
  var leaveNotices: [Notice] {
    guard data.notifications, data.notifyEvents != nil else { return [] }
    // They may have been moved or deleted since KronPal could read them last.
    let isOutdated = noAccess.contains(.calendar)
    return agenda.prefix { $0.start < day(8) }.compactMap { item in
      guard case .event(let event) = item, event.kind == .event, !event.allDay,
        !isOutdated || event.externalID == nil
      else { return nil }
      let leave = leaveTime(event)
      guard leave < event.start, leave > now else { return nil }
      return Notice(
        id: "leave:" + event.id.uuidString, title: "Time to leave",
        body: event.title + " · " + KP.time(event.start) + "–" + KP.time(event.end), date: leave,
        category: NoticeKind.leave.rawValue, subject: event.id, timer: timerID)
    }
  }
  /// The user pressed a button of a notification. It can be an old one, about a timer or an event
  /// that is long over. Then there is nothing to do.
  func answer(
    _ category: String, _ button: String, about subject: UUID? = nil, timer: UUID? = nil
  ) {
    tick()
    checkAlarm()
    let kind = NoticeKind(rawValue: category)
    let button = NoticeKind.Button(rawValue: button)
    if button != nil, let subject {
      switch kind {
      case .timeUp: guard isCurrent(subject) else { return }
      case .leave:
        guard isCurrent(timer), data.events.contains(where: { $0.id == subject && $0.end > now })
        else { return }
      case nil: break
      }
    }
    switch (kind, button) {
    case (.timeUp, .done): complete()
    // Somebody may have added time already.
    case (.timeUp, .more): if remaining <= 0 { extendFocus(5) }
    case (.timeUp, .snooze): snoozeAlarm()
    case (.leave, .pause): if running { pause() }
    case (.timeUp, nil), (.leave, nil): screen = .focus
    default: break
    }
  }
}

/// An answer to an alarm. The system can end the app at any time, which must not ring it again or
/// forget that it was snoozed.
nonisolated struct Silence: Codable, Equatable {
  let alarm: Alarm
  let until: Date
}
extension Store {
  private static let silenceKey = "alarm_silences"
  /// Those that can still matter.
  var silences: [Silence] {
    alarmMemory.silent.filter { alarm, _ in
      if case .start(let start) = alarm.reason { return start >= day(-1) }
      return alarm.taskID == current?.id
    }.map(Silence.init).sorted {
      ($0.until, $0.alarm.taskID.uuidString) < ($1.until, $1.alarm.taskID.uuidString)
    }
  }
  func saveSilences(_ silences: [Silence]) {
    guard let data = try? JSONEncoder().encode(silences) else { return }
    try? database?.setDeviceSetting(Self.silenceKey, String(decoding: data, as: UTF8.self))
  }
  func restoreSilences() {
    guard let text = try? database?.deviceSetting(Self.silenceKey),
      let saved = try? JSONDecoder().decode([Silence].self, from: Data(text.utf8))
    else { return }
    for silence in saved { alarmMemory.silent[silence.alarm] = silence.until }
    noticesChanged = true
  }
}
