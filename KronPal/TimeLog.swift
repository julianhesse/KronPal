import Foundation

/// The part of an entry that falls on one day.
struct TimeSlice: Identifiable, Equatable {
  struct ID: Hashable {
    let entry: UUID
    let day: Date
  }
  let entry: Entry
  let day: Date
  /// Nil when only the day is known.
  let start: Date?
  let seconds: Double
  var id: ID { ID(entry: entry.id, day: day) }
  var end: Date? { start?.addingTimeInterval(seconds) }
}
struct TimeDay: Identifiable {
  let day: Date
  /// Newest first. Entries without a time of day come last.
  var slices: [TimeSlice] = []
  /// The running timer's part of this day.
  var live: TimeSlice?
  var id: Date { day }
  var seconds: Double { slices.reduce(live?.seconds ?? 0) { $0 + $1.seconds } }
}

/// The log arranged by day. Days are worked out here instead of being saved, so they are right in
/// whatever time zone the log is opened.
struct TimeLog {
  /// What this was built from.
  let log: [Entry]
  private(set) var totals: [UUID: [Date: Double]] = [:]
  /// Of each entry.
  let seconds: [UUID: Double]
  /// Newest first.
  private(set) var days: [TimeDay] = []

  init(_ log: [Entry], calendar: Calendar) {
    self.log = log
    seconds = Dictionary(log.map { ($0.id, $0.seconds) }, uniquingKeysWith: max)
    var slices: [Date: [TimeSlice]] = [:]
    var near: DateInterval?
    for entry in log {
      for slice in Self.slices(entry, calendar: calendar, near: &near) {
        totals[entry.taskID, default: [:]][slice.day, default: 0] += slice.seconds
        slices[slice.day, default: []].append(slice)
      }
    }
    days = slices.sorted { $0.key > $1.key }.map { day, slices in
      TimeDay(
        day: day,
        slices: slices.sorted { ($0.start ?? .distantPast) > ($1.start ?? .distantPast) })
    }
  }

  /// `near` remembers the last day, as neighbors in the log mostly share it and looking up days is
  /// slow.
  static func slices(_ entry: Entry, calendar: Calendar, near: inout DateInterval?) -> [TimeSlice] {
    func day(of date: Date) -> DateInterval {
      if let near, near.start <= date, date < near.end { return near }
      let day = calendar.dateInterval(of: .day, for: date)!
      near = day
      return day
    }
    guard var cursor = entry.start else {
      let day = day(of: entry.day).start
      return [TimeSlice(entry: entry, day: day, start: nil, seconds: entry.seconds)]
    }
    var left = entry.seconds
    var result: [TimeSlice] = []
    repeat {
      let day = day(of: cursor)
      let seconds = min(left, day.end.timeIntervalSince(cursor))
      result.append(TimeSlice(entry: entry, day: day.start, start: cursor, seconds: seconds))
      left -= seconds
      cursor = day.end
    } while left > 0
    return result
  }
}

/// Editable copy of tracked time. Nothing reaches the store until it is saved.
struct TimeDraft: Equatable {
  let original: Entry?
  let timed: Bool
  var taskID: UUID?
  private(set) var start: Date
  private(set) var end: Date
  /// Only for entries without a time of day.
  var minutes: String
  private let opened: [Date]
  private let openedMinutes: String

  init(_ entry: Entry) {
    original = entry
    timed = entry.start != nil
    taskID = entry.taskID
    start = entry.start ?? entry.day
    end = entry.end ?? entry.day
    // Rounded like in the list. The exact seconds stay unless this is changed.
    minutes = String(max(1, Int(entry.seconds / 60)))
    opened = [start, end]
    openedMinutes = minutes
  }
  /// New time, by default the last half hour.
  init(now: Date, calendar: Calendar) {
    original = nil
    timed = true
    end = calendar.dateInterval(of: .minute, for: now)!.start
    start = end.addingTimeInterval(-1800)
    minutes = ""
    opened = [start, end]
    openedMinutes = minutes
  }

  var timeChanged: Bool { opened != [start, end] || minutes != openedMinutes }
  var changed: Bool { timeChanged || taskID != original?.taskID }
  var seconds: Double {
    guard timeChanged || original == nil else { return original!.seconds }
    if timed { return end.timeIntervalSince(start) }
    return minutes == openedMinutes ? original!.seconds : Double(Int(minutes) ?? 0) * 60
  }

  /// Another day moves the end along. Another time of day keeps it.
  mutating func setStart(_ date: Date, calendar: Calendar) {
    guard let picked = Self.picked(date, over: start, calendar: calendar) else { return }
    let days =
      calendar.dateComponents(
        [.day], from: calendar.startOfDay(for: start), to: calendar.startOfDay(for: picked)
      ).day ?? 0
    if days != 0 { end = calendar.date(byAdding: .day, value: days, to: end) ?? end }
    start = picked
  }
  mutating func setEnd(_ date: Date, calendar: Calendar) {
    end = Self.picked(date, over: end, calendar: calendar) ?? end
  }
  /// Pickers only know minutes. Nil when the same one was picked, so exact seconds survive.
  private static func picked(_ date: Date, over old: Date, calendar: Calendar) -> Date? {
    let minute = calendar.dateInterval(of: .minute, for: date)!.start
    return minute == calendar.dateInterval(of: .minute, for: old)!.start ? nil : minute
  }

  /// Why it cannot be saved, nil when it can.
  func problem(in store: Store) -> String? {
    guard let taskID else { return "Choose a task." }
    if taskID != original?.taskID, store.task(taskID) == nil {
      return "This task was deleted. Choose another one."
    }
    guard timeChanged || original == nil else { return nil }
    if timed {
      if end <= start { return "The end has to be after the start." }
      if end > store.now { return "The end is in the future." }
      return nil
    }
    if start >= store.day(1) { return "The date is in the future." }
    if minutes != openedMinutes {
      guard let n = Int(minutes), (1...525_600).contains(n) else {
        return "Use whole minutes, for example 45."
      }
    }
    return nil
  }

  fileprivate func entry(calendar: Calendar) -> Entry? {
    guard let taskID else { return nil }
    var entry = original ?? Entry(taskID: taskID, day: start, seconds: 0)
    entry.taskID = taskID
    // Syncing keeps the longer version of an entry, so a corrected one has to be a new entry.
    if let original, original.seconds != seconds { entry.id = UUID() }
    entry.seconds = seconds
    if timed { entry.start = start }
    if start != opened[0] || original == nil { entry.day = calendar.startOfDay(for: start) }
    return entry
  }
}

extension Store {
  var timeLog: TimeLog {
    let log = data.log  // Read first so views keep observing the data when the cache is warm.
    // Comparing is instant as long as the log was not touched, because both share their storage.
    if let timeLogCache, timeLogCache.log == log { return timeLogCache }
    let result = TimeLog(log, calendar: calendar)
    timeLogCache = result
    return result
  }
  /// The time since the timer was last started or saved, which is not in the log yet.
  var liveEntries: [Entry] {
    let logged = timeLog.seconds
    return entries().compactMap { entry in
      // Another device may have logged a part of it already.
      guard let saved = logged[entry.id] else { return entry }
      guard entry.seconds > saved else { return nil }
      var rest = entry
      rest.start = entry.start?.addingTimeInterval(saved)
      rest.seconds -= saved
      return rest
    }
  }
  var liveSlices: [TimeSlice] {
    var near: DateInterval?
    return liveEntries.flatMap { TimeLog.slices($0, calendar: calendar, near: &near) }
  }
  /// All tracked time including the running timer, newest day first.
  var timeDays: [TimeDay] {
    var days = timeLog.days
    for slice in liveSlices {
      let i = days.firstIndex { $0.day <= slice.day } ?? days.count
      if i == days.count || days[i].day != slice.day { days.insert(TimeDay(day: slice.day), at: i) }
      days[i].live = slice
    }
    return days
  }
  /// Other time in the same period. Worth a hint, but both can be right.
  func overlap(_ draft: TimeDraft) -> Entry? {
    guard draft.timed, draft.end > draft.start else { return nil }
    func overlaps(_ entry: Entry) -> Bool {
      guard let start = entry.start, let end = entry.end else { return false }
      return entry.id != draft.original?.id && start < draft.end && end > draft.start
    }
    return liveEntries.first(where: overlaps) ?? data.log.first(where: overlaps)
  }

  /// False when the draft is not valid.
  @discardableResult func saveTime(_ draft: TimeDraft) -> Bool {
    guard draft.problem(in: self) == nil, let new = draft.entry(calendar: calendar) else {
      return false
    }
    guard let original = draft.original else {
      changeTime("Add Time", [], [new])
      return true
    }
    // Time that is gone by now must not come back.
    if draft.changed, let old = data.log.first(where: { $0.id == original.id }) {
      changeTime("Edit Time", [old], [new])
    }
    return true
  }
  func deleteTime(_ id: UUID) {
    if let old = data.log.first(where: { $0.id == id }) { changeTime("Delete Time", [old], []) }
  }
  private func changeTime(_ name: String, _ old: [Entry], _ new: [Entry]) {
    replaceTime(old, with: new)
    record(.init(name: name, oldTime: old, newTime: new))
  }
  /// Also corrects the timer when the time is part of its countdown.
  func replaceTime(_ old: [Entry], with new: [Entry]) {
    guard !old.isEmpty || !new.isEmpty else { return }
    let ids = Set(old.map(\.id))
    // Changed or deleted elsewhere since, which wins over an older edit.
    guard ids.isSubset(of: Set(data.log.map(\.id))) else { return }
    /// Edited time stays part of the countdown. Deleted time is remembered, as undo can bring it back.
    func correct(_ elapsed: inout Double, _ logged: inout Set<UUID>?, of task: UUID) {
      guard var known = logged else { return }
      if !known.isDisjoint(with: ids) { known.formUnion(new.map(\.id)) }
      func counted(_ entries: [Entry]) -> Double {
        entries.filter { known.contains($0.id) && $0.taskID == task }.reduce(0) { $0 + $1.seconds }
      }
      elapsed = max(0, elapsed + counted(new) - counted(old))
      logged = known
    }
    var copy = data
    if var session = copy.session {
      correct(&session.elapsed, &session.logged, of: session.taskID)
      copy.session = session
    }
    for (task, var timer) in copy.left {
      correct(&timer.elapsed, &timer.logged, of: task)
      copy.left[task] = timer
    }
    let present = ids.union(new.map(\.id))
    copy.log.removeAll { present.contains($0.id) }
    copy.log += new
    data = copy
  }
}
