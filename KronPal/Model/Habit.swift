import Foundation

/// A calendar day without a time or time zone, so it stays the same day when the user travels.
nonisolated struct Day: Codable, Hashable, Comparable {
  /// Days since 1 January 1970.
  var number: Int

  private static let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
  }()
  private static let format = DateFormat(utc)
  private var noon: Date { Date(timeIntervalSince1970: Double(number) * 86400 + 43200) }

  init(number: Int) { self.number = number }
  /// The day this moment is on for the user.
  init(_ date: Date, in calendar: Calendar) {
    let offset = Double(calendar.timeZone.secondsFromGMT(for: date))
    self.init(number: Int(((date.timeIntervalSince1970 + offset) / 86400).rounded(.down)))
  }
  /// Reads a day such as 2026-12-25.
  init?(_ text: String) {
    guard !text.contains("T"), let date = Self.format.local(text) else { return nil }
    self.init(date, in: Self.utc)
  }
  var text: String { Self.format.day(noon) }
  /// The start of this day for the user.
  func date(in calendar: Calendar) -> Date { DateFormat(calendar).local(text) ?? noon }

  /// 1 for Monday to 7 for Sunday.
  var weekday: Int { ((number + 3) % 7 + 7) % 7 + 1 }
  static func < (a: Day, b: Day) -> Bool { a.number < b.number }
  static func + (day: Day, days: Int) -> Day { Day(number: day.number + days) }
  static func - (a: Day, b: Day) -> Int { a.number - b.number }

  func adding(_ count: Int, _ unit: Rhythm.Unit) -> Day {
    let part: Calendar.Component
    switch unit {
    case .day: return self + count
    case .week: return self + 7 * count
    case .month: part = .month
    case .year: part = .year
    }
    return Self.utc.date(byAdding: part, value: count, to: noon).map { Day($0, in: Self.utc) }
      ?? self
  }
}

/// When a task comes back.
nonisolated enum Rhythm: Codable, Hashable {
  enum Unit: String, Codable, CaseIterable { case day, week, month, year }
  /// Some time after it was done last.
  case after(Int, Unit)
  /// On these weekdays, 1 for Monday to 7 for Sunday. Doing it late does not move the next one.
  case on(Set<Int>)

  static let longest = 999
  static let standard = Rhythm.after(1, .week)
  /// As they are saved.
  static let weekdays = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]

  /// "Every 2 weeks" or "Every Mon and Thu".
  var text: String {
    switch self {
    case .after(1, let unit): return "Every " + unit.rawValue
    case .after(let count, let unit): return "Every \(count) \(unit.rawValue)s"
    case .on(let days):
      if days.count == 7 { return "Every day" }
      let names = days.sorted().map { Self.weekdays[$0 - 1].capitalized }
      guard names.count > 1 else { return "Every " + (names.first ?? "") }
      return "Every " + names.dropLast().joined(separator: ", ") + " and " + names.last!
    }
  }
}

/// Belongs to a task and goes away with it.
nonisolated protocol HabitPart: Identifiable, Hashable {
  var id: UUID { get }
  var taskID: UUID { get }
}
/// Makes a task come back. There is at most one for each task.
nonisolated struct Habit: Codable, Hashable, HabitPart {
  var taskID: UUID
  var rhythm: Rhythm
  /// The day the rhythm was set. Nothing before it counts as late or missed.
  var since: Day
  /// The same on every device.
  var id: UUID { UUID(stable: "habit:" + taskID.uuidString) }
}
/// A day on which a habit was done.
nonisolated struct HabitEntry: Codable, Hashable, HabitPart {
  var taskID: UUID
  var day: Day
  /// Two devices that check off the same day create the same entry, so it counts once.
  var id: UUID { UUID(stable: "habit:\(taskID.uuidString):\(day.text)") }
}

/// How a habit is going. Only calculated, never saved.
nonisolated struct HabitState: Equatable {
  struct Time: Equatable {
    /// When it was done, or the fixed day it was for.
    let day: Day
    let onTime: Bool
    /// False for a fixed day that was missed.
    var wasDone = true
  }
  let rhythm: Rhythm
  let today: Day
  /// The last day it was done.
  let last: Day?
  /// When to do it next. In the past if it is late.
  let due: Day
  /// Time left until it is due, as a share of the rhythm. 1 right after it was done, 0 once due.
  let health: Double
  /// The last times, at most 10, oldest first. Fixed days that were missed are part of it.
  let recent: [Time]

  /// From here on a habit needs attention.
  static let low = 0.2
  var isLow: Bool { health <= Self.low }
  var isLate: Bool { due < today }
  var doneToday: Bool { last == today }

  /// Two times say little about how regular something is.
  var consistency: String? {
    guard recent.count > 2 else { return nil }
    return "\(recent.count(where: \.onTime)) of the last \(recent.count) on time"
  }

  /// The days it was done have to be in order, each only once.
  init(_ rhythm: Rhythm, since: Day, days: [Day], today: Day) {
    self.rhythm = rhythm
    self.today = today
    last = days.last
    let start: Day
    switch rhythm {
    case .after(let count, let unit):
      start = days.last ?? since
      due = max(start.adding(count, unit), since)
      var times: [Time] = []
      for i in days.indices.suffix(10) where days[i] >= since {
        let before = i > 0 ? days[i - 1] : since
        let next = before.adding(count, unit)
        // A new rhythm cannot make it late before it was set.
        let limit = max(next, since) + (next - before) / 10
        times.append(Time(day: days[i], onTime: days[i] <= limit))
      }
      recent = times
    case .on(let weekdays):
      // The last fixed day up to this one.
      func fixed(_ day: Day) -> Day {
        (0..<7).lazy.map { day + -$0 }.first { weekdays.contains($0.weekday) } ?? day
      }
      func following(_ day: Day) -> Day {
        (1...7).lazy.map { day + $0 }.first { weekdays.contains($0.weekday) } ?? day + 7
      }
      // Which fixed day was done when. The last one can be made up, otherwise it is for the next.
      var done: [Day: Day] = [:]
      for day in days {
        let (last, next) = (fixed(day), following(day))
        if done[last] == nil, last >= since || day < since {
          done[last] = day
        } else if done[next] == nil, next < since || day >= since {
          done[next] = day
        }
      }
      let current = fixed(today)
      var next = current
      if current < since || done[current] != nil { next = following(current) }
      if done[next] != nil { next = following(next) }
      due = next
      start = max(fixed(next + -1), days.last ?? since)

      // A day still open is not missed yet.
      var day = following(current)
      if done[day] == nil { day = done[current] == nil ? fixed(current + -1) : current }
      var times: [Time] = []
      while day >= since, times.count < 10 {
        let time = done[day]
        times.append(Time(day: day, onTime: time.map { $0 <= day } ?? false, wasDone: time != nil))
        day = fixed(day + -1)
      }
      recent = times.reversed()
    }
    health = min(1, max(0, Double(due - today) / Double(max(1, due - start))))
  }
}

extension Store {
  /// How the habit is going, nil if the task does not repeat. Subtasks come back with their task,
  /// and Apple Reminders has its own repeats.
  func habit(_ task: WorkItem) -> HabitState? {
    guard !data.habits.isEmpty, canRepeat(task) else { return nil }
    return habitStates()[task.id]
  }
  func canRepeat(_ task: WorkItem) -> Bool {
    task.parentID == nil && task.reminderID == nil && !task.done
  }
  private func habitStates() -> [UUID: HabitState] {
    let day = Day(today, in: calendar)
    if let habitCache, habitCache.day == day { return habitCache.states }
    let days = Dictionary(grouping: data.habitLog, by: \.taskID)
    let states = Dictionary(
      data.habits.map {
        let done = days[$0.taskID, default: []].map(\.day).sorted()
        return ($0.taskID, HabitState($0.rhythm, since: $0.since, days: done, today: day))
      }, uniquingKeysWith: { first, _ in first })
    habitCache = (day, states)
    return states
  }
  /// Days it was done, oldest first.
  func habitDays(_ id: UUID) -> [Day] {
    data.habitLog.filter { $0.taskID == id }.map(\.day).sorted()
  }

  /// Checked off: done for good, or for today if it repeats.
  func ticked(_ task: WorkItem) -> Bool { task.done || habit(task)?.doneToday == true }
  /// Whether there is something to do. A habit only waits once it is nearly due.
  func waits(_ task: WorkItem) -> Bool {
    !task.done && task.id != draftID && habit(task)?.isLow != false
  }
  /// True for a habit and everything below it.
  func isInHabit(_ task: WorkItem) -> Bool {
    guard !data.habits.isEmpty else { return false }
    var seen: Set<UUID> = []
    var next: WorkItem? = task
    while let item = next, seen.insert(item.id).inserted {
      if habit(item) != nil { return true }
      next = item.parentID.flatMap { self.task($0) }
    }
    return false
  }
  /// Its deadline, or when the habit is due.
  func dueDate(_ task: WorkItem) -> Date? {
    habit(task).map { $0.due.date(in: calendar) } ?? task.deadline
  }
  func dueLabel(_ habit: HabitState) -> String {
    let days = habit.due - habit.today
    switch days {
    case ..<0: return days == -1 ? "1 day late" : "\(-days) days late"
    case 0: return "Due today"
    case 1: return "Due tomorrow"
    case ...14: return "Due in \(days) days"
    default:
      let date = habit.due.date(in: calendar)
      let format = Date.FormatStyle.dateTime.month().day()
      let sameYear = calendar.isDate(date, equalTo: today, toGranularity: .year)
      return "Due " + date.formatted(sameYear ? format : format.year())
    }
  }

  // MARK: Changing

  /// Starts, changes or, without a rhythm, ends a habit. The days it was done stay.
  func setRhythm(_ id: UUID, _ rhythm: Rhythm?) {
    let old = data.habits.first { $0.taskID == id }
    guard old?.rhythm != rhythm else { return }
    var copy = data
    copy.habits.removeAll { $0.taskID == id }
    if let rhythm {
      copy.habits.append(Habit(taskID: id, rhythm: rhythm, since: Day(today, in: calendar)))
    }
    data = copy
  }
  /// Corrects when a habit was done last. Without a new day, it was not done at all.
  func moveHabitEntry(_ id: UUID, from old: Day?, to new: Day?) {
    guard old != new else { return }
    var copy = data
    copy.habitLog.removeAll { $0.taskID == id && ($0.day == old || $0.day == new) }
    if let new { copy.habitLog.append(HabitEntry(taskID: id, day: new)) }
    data = copy
  }

  /// Records today. The habit stays open and starts over, together with its subtasks.
  func checkOff(_ item: WorkItem) {
    let entry = HabitEntry(taskID: item.id, day: Day(today, in: calendar))
    var reopened: [UUID] = []
    undoable(UndoHistory.Step.complete) {
      if !data.habitLog.contains(entry) { data.habitLog.append(entry) }
      update(item.id) {
        $0.start = nil
        $0.duration = nil
        $0.deadline = nil
      }
      var queue = [item.id]
      var seen = Set(queue)
      while let id = queue.popLast() {
        for child in children(id) where seen.insert(child.id).inserted {
          queue.append(child.id)
          guard child.done else { continue }
          reopened.append(child.id)
          update(child.id) {
            $0.setDone(false)
            $0.start = nil
            $0.duration = nil
          }
        }
      }
    }
    for id in reopened { if let step = task(id) { syncCompletion(step) } }
    if let task = task(item.id) { onComplete(task, nil) }
  }
  /// Takes back that it was done today.
  func uncheck(_ item: WorkItem) {
    // Undo saves what is being typed first, which would then be the last step.
    finishDetails()
    let entry = HabitEntry(taskID: item.id, day: Day(today, in: calendar))
    // Right after checking it off, its time and subtasks come back as well.
    if let step = history.undo.last, step.checkedOff == item.id, step.newEntries.contains(entry) {
      return undo()
    }
    undoable("Reopen") {
      data.habitLog.removeAll { $0 == entry }
      update(item.id) { _ in }
    }
  }
}
