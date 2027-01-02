import Foundation

/// What widgets know about the plan. The app writes it after each change, and a widget makes a store
/// of it for each moment it shows. So "next" and "free" mean the same there as in the app.
nonisolated struct PlanSnapshot: Codable {
  static let group = "group.com.julianhesse.kronpal"
  var projects: [Project] = []
  var tasks: [WorkItem] = []
  var events: [Appointment] = []
  var blocks: [TimeBlock] = []
  var habits: [Habit] = []
  var habitLog: [HabitEntry] = []
  var log: [Entry] = []
  var session: Session?
  var openMinute = 510
  var closeMinute = 1110
  var dismissed: Set<Date> = []
  var sync = SyncSettings()
  /// The task finished last, as long as the app offers the next one.
  var finished: UUID?
  /// Seconds the clock of the app is ahead. Only the demo has its own time.
  var ahead: Double = 0
}

extension PlanSnapshot {
  init(_ store: Store) {
    let data = store.withoutDraft(store.data)
    let from = store.day(-1)
    let until = store.day(8)
    projects = data.projects
    tasks = data.tasks.map {
      var task = $0
      // Widgets do not show notes, so these stay in the app.
      task.notes = ""
      return task
    }
    events = data.events.filter { $0.end > from && $0.start < until }.map {
      var event = $0
      event.details = $0.isFree ? EventDetails(isFree: true) : nil
      return event
    }
    blocks = data.blocks.filter { $0.end > from && $0.start < until }
    (habits, habitLog, session) = (data.habits, data.habitLog, data.session)
    // Of older time only the sum matters. The running countdown needs its own entries.
    let recent = store.day(-7)
    var sums: [UUID: Entry] = [:]
    for entry in data.log {
      if entry.day >= recent || entry.countdownID != nil && entry.countdownID == data.session?.id {
        log.append(entry)
      } else if sums[entry.taskID] != nil {
        sums[entry.taskID]!.seconds += entry.seconds
      } else {
        sums[entry.taskID] = Entry(
          id: entry.id, taskID: entry.taskID, day: store.day(-8), seconds: entry.seconds)
      }
    }
    log += sums.values.sorted { $0.id.uuidString < $1.id.uuidString }
    (openMinute, closeMinute, dismissed) = (data.openMinute, data.closeMinute, data.dismissed)
    sync.sources = data.sync.sources
    sync.colors = data.sync.colors
    finished = store.lastCompleted?.id
    let gap = store.clock.read().timeIntervalSinceNow
    ahead = abs(gap) < 1 ? 0 : gap
  }

  /// The plan as it is at a moment, which can be in the future.
  func store(at date: Date) -> Store {
    var journal = Journal()
    (journal.projects, journal.tasks, journal.events) = (projects, tasks, events)
    (journal.blocks, journal.habits, journal.habitLog) = (blocks, habits, habitLog)
    (journal.log, journal.session) = (log, session)
    (journal.openMinute, journal.closeMinute) = (openMinute, closeMinute)
    (journal.dismissed, journal.sync) = (dismissed, sync)
    let time = date.addingTimeInterval(ahead)
    // Nobody is away in a widget. Only the app decides about that.
    journal.session?.seen = time
    let store = Store(
      data: journal, clock: AppClock { time }, service: FakeCalendarService())
    store.lastCompleted = store.task(finished)
    return store
  }

  // MARK: File

  private static var file: URL? {
    FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
      .appending(path: "plan.json")
  }
  static func read() -> PlanSnapshot? {
    file.flatMap { try? Data(contentsOf: $0) }
      .flatMap { try? JSONDecoder().decode(PlanSnapshot.self, from: $0) }
  }
  func write() throws {
    guard let file = Self.file else { return }
    // Widgets on the Lock Screen also update while the iPhone is locked.
    #if os(macOS)
      let options: Data.WritingOptions = .atomic
    #else
      let options: Data.WritingOptions = [
        .atomic, .completeFileProtectionUntilFirstUserAuthentication,
      ]
    #endif
    try JSONEncoder().encode(self).write(to: file, options: options)
  }
}

/// Before leaving for an event, it takes the place of the timer where there is only room for one.
nonisolated enum LeaveSoon {
  static let lead: Double = 600
}

extension Store {
  /// When the running timer reaches its planned end.
  var timerEnd: Date? { running ? now.addingTimeInterval(remaining) : nil }
  /// Events that begin today or that one is told to leave for today, in the order of leaving.
  var departures: [(event: Appointment, leave: Date)] {
    let tomorrow = day(1)
    return (agenda(on: today) + agenda(on: tomorrow).filter { $0.start >= tomorrow })
      .compactMap { item -> (event: Appointment, leave: Date)? in
        guard case .event(let event) = item, event.kind == .event, !event.allDay, !event.isFree,
          event.start > now
        else { return nil }
        let leave = leaveTime(event)
        return event.start < tomorrow || leave - LeaveSoon.lead < tomorrow ? (event, leave) : nil
      }.sorted { ($0.leave, $0.event.start) < ($1.leave, $1.event.start) }
  }
  /// What to leave for first. It can begin after another one that needs no way.
  var nextEvent: (event: Appointment, leave: Date)? { departures.first }
  /// The event that is more important than the timer right now.
  var leavingSoon: (event: Appointment, leave: Date)? {
    nextEvent.flatMap { $0.leave.timeIntervalSince(now) <= LeaveSoon.lead ? $0 : nil }
  }
  /// "Leave in 44m", or when it starts if there is no way to it.
  func leaveLabel(_ event: Appointment) -> String {
    let leave = leaveTime(event)
    let minutes = Int((leave.timeIntervalSince(now) / 60).rounded(.up))
    let verb = leave < event.start ? "Leave" : "Starts"
    return minutes <= 0 ? verb + " now" : verb + " in " + KP.duration(minutes)
  }
  /// What to do today, as far as it is open: overdue first, then anytime, then scheduled. The task
  /// in focus comes before all of it.
  var todayTasks: [WorkItem] {
    let scheduled = agenda(on: today).compactMap { item -> WorkItem? in
      guard case .task(let task) = item, !ticked(task), task.id != draftID else { return nil }
      return task
    }
    var seen: Set<UUID> = []
    return ((current.map { [$0] } ?? []) + data.tasks.filter { overdue($0) && !data.archive.hides($0) }
      + anytime.filter { $0.deadline != nil } + withoutSteps(scheduled))
      .filter { seen.insert($0.id).inserted && !ticked($0) }
  }
  /// One line about a task in a list of today.
  func todayLine(_ task: WorkItem) -> String {
    if current?.id == task.id || overdue(task) { return status(task) ?? "" }
    guard let start = task.start else { return "Anytime today" }
    return (day(0, from: start) == today ? "" : dayName(start) + ", ") + KP.time(start) + "–"
      + KP.time(start.adding(minutes: task.minutes))
  }
  /// "34m left" for the task in focus, otherwise how long it takes.
  func lengthLabel(_ task: WorkItem) -> String {
    guard current?.id == task.id else { return KP.duration(task.minutes) }
    let minutes = Int(ceil(abs(remaining) / 60))
    return KP.duration(minutes) + (remaining < 0 ? " over" : " left")
  }
  func freeLabel(on date: Date) -> String {
    let load = capacity(on: date)
    return load.over
      ? KP.duration(load.excess) + " into your buffer"
      : KP.duration(load.limit - load.minutes) + " still free"
  }
}
