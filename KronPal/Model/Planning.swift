import Foundation

struct Capacity {
  let minutes: Int
  let limit: Int
  var excess: Int { max(0, minutes - limit) }
  var over: Bool { minutes > limit }
}
struct Move {
  let task: WorkItem
  let target: Date
  /// False when the day stays over its limit after this move.
  var clears = true
  /// Minutes the day gets back.
  var relief = 0
}
struct ProgressSummary {
  let total: Int, done: Int, estimate: Int
  let invested: Double
  let pace: Int?
}
enum AgendaItem: Identifiable {
  case task(WorkItem)
  case event(Appointment)
  case block(TimeBlock, name: String)
  var id: UUID {
    switch self {
    case .task(let t): t.id
    case .event(let e): e.id
    case .block(let b, _): b.id
    }
  }
  var start: Date {
    switch self {
    case .task(let t): t.start!
    case .event(let e): e.start
    case .block(let b, _): b.start
    }
  }
  var end: Date {
    switch self {
    case .task(let t): start.adding(minutes: t.minutes)
    case .event(let e): e.end
    case .block(let b, _): b.end
    }
  }
}
extension AgendaItem {
  /// False for what only informs about a day, so that other things can be planned at the same time.
  var takesTime: Bool {
    if case .event(let event) = self { return !event.allDay && !event.isFree }
    return true
  }
}
struct AgendaCache {
  let all: [AgendaItem]
  let days: [Date: [AgendaItem]]
  /// When to leave for an event, by when the way there ends.
  let travel: [Date: Date]
}
struct Placement: Identifiable {
  let item: AgendaItem
  let column: Int
  var columns: Int
  var id: UUID { item.id }
  static func layout(_ items: [AgendaItem]) -> [Self] {
    var result: [Self] = []
    var ends: [Date] = []
    var first = 0
    for item in items.sorted(by: { $0.start < $1.start }) {
      if ends.allSatisfy({ $0 <= item.start }) {
        first = result.count
        ends = []
      }
      let col = ends.firstIndex(where: { $0 <= item.start }) ?? ends.count
      if col == ends.count {
        ends.append(item.end)
        for i in first..<result.count { result[i].columns = ends.count }
      } else {
        ends[col] = item.end
      }
      result.append(Self(item: item, column: col, columns: ends.count))
    }
    return result
  }
}
extension Store {
  var agenda: [AgendaItem] { indexed().all }
  func agenda(on date: Date) -> [AgendaItem] { indexed().days[day(0, from: date)] ?? [] }
  /// Sorted once per change. Scrolling asks for many days and must not sort years of events.
  private func indexed() -> AgendaCache {
    let journal = data  // Read first so views keep observing the data when the cache is warm.
    if let agendaCache { return agendaCache }
    let archive = journal.archive
    let all =
      (journal.tasks.filter { $0.start != nil && !archive.hides($0) }.map(AgendaItem.task)
      + journal.events.map(AgendaItem.event)
      + journal.blocks.filter { !archive.contains($0) }.map { .block($0, name: journal.name(of: $0)) }).sorted { $0.start < $1.start }
    var days: [Date: [AgendaItem]] = [:]
    for item in all {
      var cursor = day(0, from: item.start)
      repeat {
        days[cursor, default: []].append(item)
        cursor = day(1, from: cursor)
      } while cursor < item.end
    }
    let result = AgendaCache(
      all: all, days: days,
      travel: Dictionary(
        firstWins: journal.events.filter { $0.kind == .travel }.map { ($0.end, $0.start) }))
    agendaCache = result
    return result
  }
  var upcoming: [AgendaItem] { agenda.filter(isUpcoming) }
  private func isUpcoming(_ item: AgendaItem) -> Bool {
    guard item.start > minute else { return false }
    switch item {
    case .task(let t): return !t.done && t.id != data.session?.taskID && t.id != draftID
    case .event(let e): return !e.allDay && e.kind == .event
    case .block(let b, _): return !openTasks(in: b, limit: 1).isEmpty
    }
  }
  var stillOpen: [WorkItem] { openTasks(in: agenda) }
  private func openTasks(in items: [AgendaItem], from first: Date = .distantPast) -> [WorkItem] {
    let focused = data.session?.taskID
    let cutoff = minute
    let open = items.prefix { $0.start <= cutoff }.compactMap { item -> WorkItem? in
      guard case .task(let task) = item, item.start >= first, !task.done, task.id != focused,
        task.id != draftID
      else { return nil }
      return task
    }
    return withoutSteps(open)
  }
  /// A step inside its parent's block is part of the same plan.
  func withoutSteps(_ open: [WorkItem]) -> [WorkItem] {
    let blocks = Dictionary(firstWins: open.map { ($0.id, AgendaItem.task($0)) })
    return open.filter { task in
      let step = AgendaItem.task(task)
      return !parents(of: task).contains { parent in
        guard let block = blocks[parent.id] else { return false }
        return block.start <= step.start && step.end <= block.end
      }
    }
  }
  /// Focus already shows the steps of the current task.
  private func outsideFocus(_ item: AgendaItem) -> Bool {
    guard case .task(let task) = item, let focused = current else { return true }
    if let parent = task.parentID, contains(parent, in: focused.id) { return false }
    if let parent = focused.parentID, contains(parent, in: task.id) { return false }
    return true
  }
  /// Today's late tasks and running blocks, with tasks first at the same time.
  private func dueItems(in items: [AgendaItem]) -> [AgendaItem] {
    let late = openTasks(in: items, from: today).map(AgendaItem.task)
    let cutoff = minute
    let running = items.prefix { $0.start <= cutoff }.filter { item in
      guard case .block(let block, _) = item else { return false }
      return block.end > cutoff && !openTasks(in: block, limit: 1).isEmpty
    }
    return running.isEmpty ? late : (late + running).sorted { $0.start < $1.start }
  }
  var alarmItems: [AgendaItem] {
    let items = agenda(on: today)
    // An imported start can fall between the minute mark and the current second.
    let started = items.prefix { $0.start <= now }.filter(isUpcoming)
    return (dueItems(in: items) + started).filter(outsideFocus)
  }
  /// What to do next: an event you have to leave for, then what is late today, then the plan.
  var nextItems: [AgendaItem] { nextItems(limit: .max) }
  func nextItems(limit: Int) -> [AgendaItem] {
    nextItems(limit: limit, leaving: eventSoon)
  }
  func nextItems(limit: Int, leaving: Appointment?) -> [AgendaItem] {
    guard limit > 0 else { return [] }
    var result: [AgendaItem] = []
    if let leaving {
      result.append(.event(leaving))
      if result.count == limit { return result }
    }
    for item in dueItems(in: agenda(on: today)) where outsideFocus(item) {
      result.append(item)
      if result.count == limit { return result }
    }
    for item in agenda where item.id != leaving?.id && isUpcoming(item) && outsideFocus(item) {
      result.append(item)
      if result.count == limit { break }
    }
    return result
  }
  var next: AgendaItem? { nextItems(limit: 1).first }
  // While paused, warn at the start of the departure minute, never after it.
  func minutesUntil(_ date: Date) -> Int {
    if running { return Int(ceil(date.timeIntervalSince(now) / 60)) }
    return Int(date.timeIntervalSince(minute) / 60)
  }
  /// The event to leave for within 15 minutes. Nothing planned earlier may hide it.
  var eventSoon: Appointment? {
    let cutoff = running ? max(minute, now) : minute
    var best: Appointment?
    var earliest = Date.distantFuture
    for event in data.events where event.kind == .event && !event.allDay && event.start > cutoff {
      let leave = leaveTime(event)
      // The agenda breaks equal departure times by start, then by calendar order.
      if minutesUntil(leave) <= 15,
        leave < earliest || leave == earliest && event.start < (best?.start ?? .distantFuture)
      {
        best = event
        earliest = leave
      }
    }
    return best
  }
  /// The task that can be started now, nil when an event comes first.
  var nextTask: WorkItem? { taskToStart(next) }
  func taskToStart(_ item: AgendaItem?) -> WorkItem? {
    switch item {
    case .task(let task): task
    case .block(let block, _): openTasks(in: block, limit: 1).first
    case .event, nil: nil
    }
  }
  /// Time that is running stands for its first task.
  func nextTitle(_ item: AgendaItem) -> String {
    guard case .block(let block, _) = item, block.start <= minute,
      let task = openTasks(in: block, limit: 1).first
    else { return item.label }
    return task.title
  }
  func leaveTime(_ event: Appointment) -> Date {
    indexed().travel[event.start] ?? event.start
  }
  /// Things at the same time count once, such as tasks planned inside time set aside for them.
  func capacity(on date: Date, without id: UUID? = nil) -> Capacity {
    let begin = day(0, from: date)
    let end = day(1, from: date)
    var seconds: Double = 0
    var counted = begin
    for item in agenda(on: date) where item.id != id {
      if !item.takesTime { continue }
      if case .event(let e) = item, e.kind == .rest { continue }
      let until = min(item.end, end)
      guard until > counted else { continue }
      seconds += until.timeIntervalSince(max(item.start, counted))
      counted = until
    }
    return Capacity(minutes: Int(seconds / 60), limit: (data.closeMinute - data.openMinute) * 4 / 5)
  }
  func suggestion(on date: Date) -> Move? {
    let base = day(0, from: date)
    let load = capacity(on: base)
    guard load.over, !data.dismissed.contains(base), base >= today else { return nil }
    let focused = data.session?.taskID
    // Moving a task away only helps as far as nothing else fills its time.
    let candidates = data.tasks.filter { t in
      !t.done && t.id != focused
        && t.start.map { calendar.isDate($0, inSameDayAs: base) } == true
    }.map { (task: $0, relief: load.minutes - capacity(on: base, without: $0.id).minutes) }
      .filter { $0.relief > 0 }
    // Important tasks only move when nothing else can.
    for isImportant in [false, true] {
      let some = candidates.filter { $0.task.important == isImportant }
      // Prefer a move that frees the whole buffer, latest first. Otherwise the largest relief.
      let clearing = some.filter { $0.relief >= load.excess }
        .sorted { $0.task.start! > $1.task.start! }
      let partial = some.filter { $0.relief < load.excess }.sorted { $0.relief > $1.relief }
      if let move = move(clearing, from: base, clears: true)
        ?? move(partial, from: base, clears: false)
      {
        return move
      }
    }
    return nil
  }
  private func move(
    _ candidates: [(task: WorkItem, relief: Int)], from base: Date, clears: Bool
  ) -> Move? {
    guard !candidates.isEmpty else { return nil }
    // Past the last scheduled item the next day is completely free. One planned for the year 2226 by
    // mistake must not make this search go on until then.
    let last = min(max(base, agenda.map(\.end).max() ?? base), day(60, from: base))
    var target = day(1, from: base)
    while target <= day(1, from: last) {
      let capacity = capacity(on: target)
      for (t, relief) in candidates where t.minutes + capacity.minutes <= capacity.limit {
        if let deadline = t.deadline, day(0, from: deadline) <= target { continue }
        if let start = time(for: t, on: target) {
          return Move(task: t, target: start, clears: clears, relief: relief)
        }
      }
      target = day(1, from: target)
    }
    return nil
  }
  func move(_ suggestion: Move) {
    undoable("Move") { update(suggestion.task.id) { $0.start = suggestion.target } }
  }
  func moveToTomorrow(_ task: WorkItem) {
    guard let target = time(for: task, on: day(1)) else { return }
    move(Move(task: task, target: target))
  }
  /// The same time of day if it is free, otherwise the first one that is. On a full day the task
  /// overlaps something, as moving it is still up to the user.
  private func time(for task: WorkItem, on day: Date) -> Date? {
    guard let start = task.start else { return nil }
    let time = calendar.dateComponents([.hour, .minute], from: start)
    guard
      let same = calendar.date(bySettingHour: time.hour!, minute: time.minute!, second: 0, of: day)
    else { return nil }
    if isFree(same, task.minutes, except: task.id) { return same }
    return freeSlot(task.minutes, on: day, except: task.id) ?? same
  }
  func removeTime(_ task: WorkItem) {
    undoable("Remove time") {
      update(task.id) {
        $0.start = nil
        $0.duration = nil
      }
    }
  }
  func keep(_ date: Date) { data.dismissed.insert(day(0, from: date)) }
  /// Late, unless a habit has a new time already.
  func overdue(_ t: WorkItem) -> Bool {
    if let habit = habit(t) { return habit.isLate && (t.start ?? .distantPast) < today }
    return !t.done && (t.deadline ?? .distantFuture) < today
  }
  var attention: [WorkItem] {
    let day = today
    let stale = calendar.date(byAdding: .day, value: -21, to: minute)!
    let archive = data.archive
    return data.tasks.filter {
      guard !archive.hides($0) else { return false }
      if let habit = habit($0) { return habit.isLow && ($0.start ?? .distantPast) < day }
      guard !$0.done else { return false }
      return ($0.deadline ?? .distantFuture) < day || $0.touched <= stale && !isInHabit($0)
    }
  }
  /// Due today first, then what is important, then what was touched last.
  var anytime: [WorkItem] {
    let flagged = Set(attention.map(\.id))
    let focused = data.session?.taskID
    let archive = data.archive
    return data.tasks.filter { t in
      !t.done && !archive.contains(t) && t.start == nil && (t.parentID == nil || t.deadline != nil) && t.id != focused
        && !flagged.contains(t.id) && habit(t) == nil
        && (t.deadline == nil || calendar.isDate(t.deadline!, inSameDayAs: today))
    }.sorted {
      ($0.deadline == nil ? 1 : 0, $0.important ? 0 : 1, $1.touched)
        < ($1.deadline == nil ? 1 : 0, $1.important ? 0 : 1, $0.touched)
    }
  }
  func projectSeconds(_ id: UUID, on date: Date? = nil) -> Double {
    data.tasks.filter { $0.projectID == id }.reduce(0) { $0 + invested($1.id, on: date) }
  }
  /// Without those in archived groups.
  func tasks(in project: Project) -> [WorkItem] {
    let archived = Set(self.project(project.id)?.groups.filter { $0.archived != nil }.map(\.id) ?? [])
    return data.tasks.filter {
      $0.projectID == project.id && $0.groupID.map(archived.contains) != true
    }
  }
  /// How far a project is. Archived groups do not count, neither what is done nor what is left.
  func progress(_ p: Project, without id: UUID? = nil) -> ProgressSummary {
    // Habits are never finished, but the project can be.
    let tasks = tasks(in: p)
    let roots = tasks.filter { $0.parentID == nil && $0.id != id && habit($0) == nil }
    let estimate = roots.reduce(0) { $0 + $1.estimate }
    let seconds = tasks.reduce(0) { $0 + invested($1.id) }
    let habits = tasks.filter(isInHabit)
    let spent = seconds - habits.reduce(0) { $0 + invested($1.id) }
    let pace = p.deadline.map { deadline in
      let days = max(
        1, calendar.dateComponents([.day], from: today, to: day(0, from: deadline)).day!)
      return Int(ceil(max(0, Double(estimate) - spent / 60) / Double(days)))
    }
    return ProgressSummary(
      total: roots.count, done: roots.filter(\.done).count, estimate: estimate, invested: seconds,
      pace: pace)
  }
}
