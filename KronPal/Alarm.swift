import Foundation

#if os(macOS)
  import AppKit
#endif

/// Something that needs an answer: a planned task is due, or the focus time is over.
struct Alarm: Hashable {
  enum Reason: Hashable {
    /// A task moved to a new time gets a new alarm.
    case start(Date)
    /// The same after adding time.
    case timeUp(planned: Double)
  }
  /// The task, or the time block that begins.
  let taskID: UUID
  let reason: Reason
  var isStart: Bool { if case .start = reason { true } else { false } }
}

/// What the alarm did so far. Only kept while KronPal is open.
struct AlarmMemory {
  /// Answered alarms stay silent forever, snoozed ones until this moment.
  var silent: [Alarm: Date] = [:]
  var began = Date.distantPast
  var rang = Date.distantPast
}

extension Store {
  static let snoozeMinutes = 5
  /// How long a late task still asks to be started, even if it was planned to be shorter.
  static let alarmWindow: Double = 1800

  /// Everything there is an alarm for right now, answered or not.
  private var dueAlarms: [Alarm] {
    guard data.alarms, awaySince == nil else { return [] }
    var due = nextItems.compactMap { item -> Alarm? in
      guard item.start <= now else { return nil }
      let alarm = Alarm(taskID: item.id, reason: .start(item.start))
      if case .block(let block, _) = item { return workedOn(block) ? nil : alarm }
      guard case .task(let task) = item else { return nil }
      let window = max(item.end, item.start.addingTimeInterval(Self.alarmWindow))
      // A snoozed alarm comes back, however late it is by then.
      guard now < window || alarmMemory.silent[alarm] != nil, !workedOn(task, since: item.start)
      else { return nil }
      return alarm
    }
    // Those planned before midnight are not part of today any more.
    let snoozed = alarmMemory.silent.filter { $0.value != .distantFuture }.keys
    due += snoozed.filter { alarm in
      guard case .start(let start) = alarm.reason, !due.contains(alarm),
        let task = task(alarm.taskID), task.start == start, !task.done, task.id != current?.id,
        !data.archive.contains(task)
      else { return false }
      return !workedOn(task, since: start)
    }
    if running, ownsTimer, remaining <= 0, let current {
      due.append(Alarm(taskID: current.id, reason: .timeUp(planned: planned)))
    }
    return due
  }
  /// True for a task that was started on time and then left for another one.
  private func workedOn(_ task: WorkItem, since date: Date) -> Bool {
    data.log.contains {
      $0.taskID == task.id && $0.start.map { [seconds = $0.seconds] in $0 + seconds > date } == true
    }
  }

  /// True once any task of the project or group was worked on in this time.
  private func workedOn(_ block: TimeBlock) -> Bool {
    if let current, block.covers(current) { return true }
    let tasks = Set(data.tasks.filter(block.covers).map(\.id))
    return data.log.contains {
      tasks.contains($0.taskID)
        && $0.start.map { [seconds = $0.seconds] in $0 + seconds > block.start } == true
    }
  }

  /// Runs every second. Rings for a new alarm, then again after each delay until it is answered.
  func checkAlarm() {
    let due = dueAlarms.filter { now >= alarmMemory.silent[$0] ?? .distantPast }
    guard let first = due.first else { return endAlarm() }
    if let alarm, due.contains(alarm) {
      // Nobody is there after half an hour. The alarm stays on screen.
      guard let delay = data.alarmRepeat, now.timeIntervalSince(alarmMemory.began) < 1800,
        now.timeIntervalSince(alarmMemory.rang) >= Double(delay)
      else { return }
    } else {
      alarm = first
      alarmMemory.began = now
    }
    alarmMemory.rang = now
    onAlarm(true)
  }
  /// Ends the alarm at once when what the user just did has settled it.
  func settleAlarm() { if let alarm, !dueAlarms.contains(alarm) { endAlarm() } }
  /// Changing the plan by hand is an answer, also when the time is still over afterwards.
  func settleTimeUp() {
    if remaining <= 0, let current {
      alarmMemory.silent[Alarm(taskID: current.id, reason: .timeUp(planned: planned))] =
        .distantFuture
    }
    settleAlarm()
  }
  /// More time from now on, however long it has been over already.
  func extendFocus(_ minutes: Int) {
    tick()
    let planned = elapsed + Double(minutes) * 60
    data.session?.planned = planned
    settleAlarm()
  }
  private func endAlarm() {
    guard alarm != nil else { return }
    alarm = nil
    onAlarm(false)
  }
  /// Answers everything that is due, so that the next alarm does not follow right away.
  private func silenceAlarm(until date: Date) {
    for alarm in dueAlarms where alarmMemory.silent[alarm] ?? .distantPast <= now {
      alarmMemory.silent[alarm] = date
    }
    endAlarm()
  }
  func dismissAlarm() { silenceAlarm(until: .distantFuture) }
  func snoozeAlarm() { silenceAlarm(until: now + Double(Self.snoozeMinutes) * 60) }

  /// The title of the task, or what the time is set aside for.
  var alarmName: String? {
    task(alarm?.taskID)?.title ?? block(alarm?.taskID).map(data.name(of:))
  }
  /// Starts the task. For a time block, shows what there is to pick from.
  func startAlarm() {
    if let task = task(alarm?.taskID) {
      focus(on: task)
    } else if let block = block(alarm?.taskID) {
      focus(on: block)
    }
  }
  /// The time block needs no alarm any more.
  func answerAlarm(of block: TimeBlock) {
    guard block.start <= now else { return }
    alarmMemory.silent[Alarm(taskID: block.id, reason: .start(block.start))] = .distantFuture
    if alarm?.taskID == block.id { endAlarm() }
  }
  var alarmTitle: String { alarm?.isStart == true ? "Time to start" : "Time is up" }
  var alarmDetail: String {
    guard let alarm else { return "" }
    switch alarm.reason {
    case .start(let start):
      let minutes = task(alarm.taskID)?.minutes ?? block(alarm.taskID)?.duration ?? 0
      let end = start.addingTimeInterval(Double(minutes) * 60)
      return focusClockTime(start) + "–" + focusClockTime(end)
    case .timeUp(let planned): return KP.duration(Int(planned / 60)) + " planned"
    }
  }
}

/// Made by Tools/make-sounds.py, like the other sounds.
nonisolated enum AlarmSound: String, Codable, CaseIterable {
  case stride, lark, conga, sail, prism
  static let standard = Self.stride
  /// Seconds between two rings to pick from in Settings.
  static let delays = [30, 60, 120, 300, 600]

  var name: String {
    switch self {
    case .stride: "Stride"
    case .lark: "Skylark"
    case .conga: "Conga"
    case .sail: "Sail"
    case .prism: "Prism"
    }
  }
  var detail: String {
    switch self {
    case .stride: "Brisk plucked strings"
    case .lark: "Airy flute call"
    case .conga: "Syncopated hand drums"
    case .sail: "Three swelling chords"
    case .prism: "Dancing glass bars"
    }
  }
  #if os(macOS)
    var sound: NSSound? {
      Bundle.main.url(forResource: "alarm-\(rawValue)", withExtension: "m4a")
        .flatMap { NSSound(contentsOf: $0, byReference: false) }
    }
  #endif
}
