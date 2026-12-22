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
}
struct ProgressSummary {
  let total: Int, done: Int, estimate: Int
  let invested: Double
  let pace: Int?
}
enum AgendaItem: Identifiable {
  case task(WorkItem)
  case event(Appointment)
  var id: UUID {
    switch self {
    case .task(let t): t.id
    case .event(let e): e.id
    }
  }
  var start: Date {
    switch self {
    case .task(let t): t.start!
    case .event(let e): e.start
    }
  }
  var end: Date {
    switch self {
    case .task(let t): start.addingTimeInterval(Double(t.minutes) * 60)
    case .event(let e): e.end
    }
  }
}
struct AgendaCache {
  let all: [AgendaItem]
  let days: [Date: [AgendaItem]]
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
    let all =
      (journal.tasks.filter { $0.start != nil }.map(AgendaItem.task)
      + journal.events.map(AgendaItem.event)).sorted { $0.start < $1.start }
    var days: [Date: [AgendaItem]] = [:]
    for item in all {
      var cursor = day(0, from: item.start)
      repeat {
        days[cursor, default: []].append(item)
        cursor = day(1, from: cursor)
      } while cursor < item.end
    }
    let result = AgendaCache(all: all, days: days)
    agendaCache = result
    return result
  }
  var upcoming: [AgendaItem] {
    let focused = data.session?.taskID
    return agenda.filter { item in
      guard item.start > now else { return false }
      switch item {
      case .task(let t): return !t.done && t.id != focused
      case .event(let e): return !e.allDay && e.kind == .event
      }
    }
  }
  var next: AgendaItem? { upcoming.first }
  func leaveTime(_ event: Appointment) -> Date {
    data.events.first { $0.kind == .travel && $0.end == event.start }?.start ?? event.start
  }
  func capacity(on date: Date) -> Capacity {
    let begin = day(0, from: date)
    let end = day(1, from: date)
    var seconds: Double = 0
    for item in agenda(on: date) {
      if case .event(let e) = item, e.kind == .rest || e.allDay { continue }
      seconds += min(item.end, end).timeIntervalSince(max(item.start, begin))
    }
    return Capacity(minutes: Int(seconds / 60), limit: (data.closeMinute - data.openMinute) * 4 / 5)
  }
  func suggestion(on date: Date) -> Move? {
    let base = day(0, from: date)
    let load = capacity(on: base)
    guard load.over, !data.dismissed.contains(base), base >= today else { return nil }
    let candidates = data.tasks.filter { t in
      !t.done && t.id != current?.id
        && t.start.map { calendar.isDate($0, inSameDayAs: base) } == true
    }
    // Prefer a move that frees the whole buffer, latest first. Otherwise the largest relief.
    let clearing = candidates.filter { $0.minutes >= load.excess }.sorted { $0.start! > $1.start! }
    let partial = candidates.filter { $0.minutes < load.excess }.sorted { $0.minutes > $1.minutes }
    return move(clearing, from: base, clears: true) ?? move(partial, from: base, clears: false)
  }
  private func move(_ candidates: [WorkItem], from base: Date, clears: Bool) -> Move? {
    guard !candidates.isEmpty else { return nil }
    // Past the last scheduled item the next day is completely free.
    let last = max(base, agenda.map(\.end).max() ?? base)
    var target = day(1, from: base)
    while target <= day(1, from: last) {
      let capacity = capacity(on: target)
      for t in candidates where t.minutes + capacity.minutes <= capacity.limit {
        if let deadline = t.deadline, day(0, from: deadline) <= target { continue }
        let time = calendar.dateComponents([.hour, .minute], from: t.start!)
        if let start = calendar.date(
          bySettingHour: time.hour!, minute: time.minute!, second: 0, of: target)
        {
          return Move(task: t, target: start, clears: clears)
        }
      }
      target = day(1, from: target)
    }
    return nil
  }
  func move(_ suggestion: Move) {
    undoable("Move") { update(suggestion.task.id) { $0.start = suggestion.target } }
  }
  func keep(_ date: Date) { data.dismissed.insert(day(0, from: date)) }
  func overdue(_ t: WorkItem) -> Bool { !t.done && (t.deadline ?? .distantFuture) < today }
  var attention: [WorkItem] {
    let day = today
    let stale = calendar.date(byAdding: .day, value: -21, to: now)!
    return data.tasks.filter {
      !$0.done && (($0.deadline ?? .distantFuture) < day || $0.touched <= stale)
    }
  }
  var anytime: [WorkItem] {
    let flagged = Set(attention.map(\.id))
    let focused = data.session?.taskID
    return data.tasks.filter { t in
      !t.done && t.start == nil && (t.parentID == nil || t.deadline != nil) && t.id != focused
        && !flagged.contains(t.id)
        && (t.deadline == nil || calendar.isDate(t.deadline!, inSameDayAs: today))
    }
  }
  func projectSeconds(_ id: UUID, on date: Date? = nil) -> Double {
    data.tasks.filter { $0.projectID == id }.reduce(0) { $0 + invested($1.id, on: date) }
  }
  func progress(_ p: Project) -> ProgressSummary {
    let roots = data.tasks.filter { $0.projectID == p.id && $0.parentID == nil }
    let estimate = roots.reduce(0) { $0 + $1.estimate }
    let seconds = projectSeconds(p.id)
    let pace = p.deadline.map { deadline in
      let days = max(
        1, calendar.dateComponents([.day], from: today, to: day(0, from: deadline)).day!)
      return Int(ceil(max(0, Double(estimate) - seconds / 60) / Double(days)))
    }
    return ProgressSummary(
      total: roots.count, done: roots.filter(\.done).count, estimate: estimate, invested: seconds,
      pace: pace)
  }
}
