import Foundation
import Observation

enum Screen: Hashable {
  case overview, focus
  case project(UUID)
}
enum Hue: String, Codable, CaseIterable { case blue, orange, green, purple }
struct Project: Codable, Identifiable {
  var id = UUID()
  var name: String
  var color: Hue
  var deadline: Date?
  var groups: [TaskGroup] = [TaskGroup(name: "Tasks")]
}
struct TaskGroup: Codable, Identifiable {
  var id = UUID()
  var name: String
}
struct WorkItem: Codable, Identifiable {
  var id = UUID()
  var title: String
  var projectID: UUID?
  var groupID: UUID?
  var parentID: UUID?
  var estimate: Int = 30
  var start: Date?
  var duration: Int?
  var deadline: Date?
  var done = false
  var touched: Date
  var reminderID: String?
  var minutes: Int { duration ?? estimate }
}
struct Appointment: Codable, Identifiable {
  enum Kind: String, Codable { case event, travel, rest }
  var id = UUID()
  var title: String
  var start: Date
  var duration: Int
  var kind: Kind = .event
  var allDay = false
  var externalID: String?
  var end: Date { start.addingTimeInterval(Double(duration) * 60) }
}
struct Note: Codable, Identifiable {
  var id = UUID()
  var text: String
  var projectID: UUID?
}
struct Entry: Codable {
  var taskID: UUID
  var day: Date
  var seconds: Double
}
struct Session: Codable {
  var taskID: UUID
  var planned: Double
  var elapsed: Double = 0
  var since: Date?
  /// Last moment the app was known to be awake with this timer running.
  var seen: Date?
  /// Start of a gap (sleep, quit or crash) the user has not yet confirmed as work.
  var awaySince: Date?
}
struct Journal: Codable {
  var projects: [Project] = []
  var tasks: [WorkItem] = []
  var events: [Appointment] = []
  var notes: [Note] = []
  var log: [Entry] = []
  var session: Session?
  var openMinute = 510
  var closeMinute = 1110
  var dismissed: Set<Date> = []
  var syncEnabled = false
  /// Reminders deleted here only. They stay in Apple Reminders but are not imported again.
  var hiddenReminders: Set<String> = []
}
struct AppClock {
  var read: () -> Date = { Date() }
  static func anchored(_ date: Date) -> Self {
    let origin = Date()
    return Self { date.addingTimeInterval(Date().timeIntervalSince(origin)) }
  }
}

@Observable final class Store {
  var data: Journal {
    didSet {
      logTotals = nil
      agendaCache = nil
      save()
    }
  }
  /// Seconds per task and day, rebuilt after a change so views never scan the whole log.
  @ObservationIgnored var agendaCache: AgendaCache?
  @ObservationIgnored private var logTotals: [UUID: [Date: Double]]?
  var screen: Screen = .overview
  private(set) var now: Date
  let calendar: Calendar
  let clock: AppClock
  private let file: URL?
  var errorMessage: String?
  var service: any CalendarService
  var connected: Bool { data.syncEnabled }
  var lastCompleted: WorkItem?
  private var removed: [(Int, WorkItem)] = []
  var canUndo: Bool { !removed.isEmpty }
  init(
    data: Journal = Journal(), clock: AppClock = AppClock(), calendar: Calendar = .current,
    file: URL? = nil, service: any CalendarService
  ) {
    self.clock = clock
    self.calendar = calendar
    self.now = clock.read()
    self.service = service
    var initial = data
    var destination = file
    if let file, FileManager.default.fileExists(atPath: file.path) {
      do { initial = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: file)) } catch {
        destination = nil
        errorMessage = "Could not load your data. Saving is disabled to protect the original file."
      }
    }
    self.file = destination
    self.data = initial
    self.seen = initial.session?.seen ?? initial.session?.since ?? now
    tick()
  }
  /// Gaps longer than this are not counted until the user confirms them.
  static let awayLimit: Double = 600
  @ObservationIgnored private var seen = Date.distantPast
  func tick() {
    let date = clock.read()
    if running, date.timeIntervalSince(seen) > Self.awayLimit { stepAway(at: seen) }
    seen = date
    now = date
    if running, date.timeIntervalSince(data.session?.seen ?? .distantPast) >= 60 {
      data.session?.seen = date
    }
  }
  /// Saves the time up to the gap and holds the timer until the user answers.
  private func stepAway(at date: Date) {
    guard var s = data.session, let since = s.since else { return }
    let start = max(since, date)
    now = start
    var next = data
    next.log += entries()
    s.elapsed += start.timeIntervalSince(since)
    s.since = nil
    s.awaySince = start
    next.session = s
    data = next
  }
  var awaySince: Date? { data.session?.awaySince }
  /// Answer to "Were you still working?". Yes counts the gap and keeps going, no stays paused.
  func resolveAway(worked: Bool) {
    guard var s = data.session, let start = s.awaySince else { return }
    tick()
    s.awaySince = nil
    if worked {
      s.since = start
      s.seen = now
    }
    data.session = s
  }
  func save() {
    guard let file else { return }
    do {
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try JSONEncoder().encode(data).write(to: file, options: .atomic)
    } catch { errorMessage = error.localizedDescription }
  }
  var today: Date { calendar.startOfDay(for: now) }
  func day(_ offset: Int, from date: Date? = nil) -> Date {
    calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: date ?? now))!
  }
  func task(_ id: UUID?) -> WorkItem? { data.tasks.first { $0.id == id } }
  func project(_ id: UUID?) -> Project? { data.projects.first { $0.id == id } }
  func children(_ id: UUID) -> [WorkItem] { data.tasks.filter { $0.parentID == id } }
  func color(_ item: WorkItem) -> Hue { project(item.projectID)?.color ?? .blue }
  var current: WorkItem? { task(data.session?.taskID) }
  var running: Bool { data.session?.since != nil }
  var live: Double { data.session?.since.map { max(0, now.timeIntervalSince($0)) } ?? 0 }
  var elapsed: Double { (data.session?.elapsed ?? 0) + live }
  var planned: Double { data.session?.planned ?? 0 }
  var remaining: Double { planned - elapsed }
  var fraction: Double { planned > 0 ? max(0, remaining / planned) : 0 }
  var timerText: String {
    let n = Int(ceil(abs(remaining)))
    return (remaining < 0 ? "+" : "") + String(format: "%02d:%02d", n / 60, n % 60)
  }
  func start(_ item: WorkItem) {
    guard let item = task(item.id), !item.done else { return }
    if current?.id == item.id {
      resume()
      return
    }
    checkpoint()
    lastCompleted = nil
    data.session = Session(
      taskID: item.id, planned: Double(item.estimate) * 60, since: now, seen: now)
    update(item.id) { $0.touched = now }
  }
  private func entries() -> [Entry] {
    guard let s = data.session, var cursor = s.since else { return [] }
    var result: [Entry] = []
    while cursor < now {
      let end = min(day(1, from: cursor), now)
      result.append(
        Entry(
          taskID: s.taskID, day: calendar.startOfDay(for: cursor),
          seconds: end.timeIntervalSince(cursor)))
      cursor = end
    }
    return result
  }
  func checkpoint(pause: Bool = false) {
    tick()
    guard var s = data.session, let since = s.since else { return }
    var next = data
    next.log += entries()
    s.elapsed += live
    s.since = pause ? nil : max(since, now)
    s.seen = now
    next.session = s
    data = next
  }
  func pause() { checkpoint(pause: true) }
  func resume() {
    tick()
    guard !running, var s = data.session else { return }
    s.since = now
    s.seen = now
    s.awaySince = nil
    data.session = s
  }
  func toggleTimer() { if running { pause() } else { resume() } }
  func adjust(_ minutes: Int) {
    tick()
    let delta = Double(minutes) * 60
    let change = max(-max(0, remaining), delta)
    data.session?.planned += change
  }
  func invested(_ id: UUID, on date: Date? = nil) -> Double {
    let day = date.map { calendar.startOfDay(for: $0) }
    let days = totals()[id]
    let saved = day.map { days?[$0] ?? 0 } ?? days?.values.reduce(0, +) ?? 0
    guard data.session?.taskID == id else { return saved }
    return entries().filter { day == nil || $0.day == day }.reduce(saved) { $0 + $1.seconds }
  }
  private func totals() -> [UUID: [Date: Double]] {
    let log = data.log  // Read first so views keep observing the data when the cache is warm.
    if let logTotals { return logTotals }
    var starts: [Date: Date] = [:]
    var result: [UUID: [Date: Double]] = [:]
    for entry in log {
      let day = starts[entry.day] ?? calendar.startOfDay(for: entry.day)
      starts[entry.day] = day
      result[entry.taskID, default: [:]][day, default: 0] += entry.seconds
    }
    logTotals = result
    return result
  }
  func complete() { if let current { toggleDone(current) } }
  func toggleDone(_ item: WorkItem) {
    guard let item = task(item.id) else { return }
    tick()
    if current?.id == item.id {
      checkpoint()
      data.session = nil
      lastCompleted = item
    }
    update(item.id) {
      $0.done.toggle()
      $0.touched = now
    }
    if connected, let id = item.reminderID {
      do { try service.setCompleted(id, !item.done) } catch {
        errorMessage = error.localizedDescription
      }
    }
  }
  func update(_ id: UUID, _ change: (inout WorkItem) -> Void) {
    guard let i = data.tasks.firstIndex(where: { $0.id == id }) else { return }
    var copy = data.tasks[i]
    change(&copy)
    copy.touched = clock.read()
    data.tasks[i] = copy
  }
  @discardableResult func addTask(
    _ title: String, projectID: UUID? = nil, groupID: UUID? = nil, parentID: UUID? = nil,
    estimate: Int = 30, start: Date? = nil, deadline: Date? = nil
  ) -> WorkItem {
    let parent = task(parentID)
    let pid = parent?.projectID ?? projectID
    let item = WorkItem(
      title: title, projectID: pid,
      groupID: parent?.groupID ?? groupID ?? project(pid)?.groups.first?.id, parentID: parentID,
      estimate: max(1, estimate), start: start, deadline: deadline, touched: clock.read())
    data.tasks.append(item)
    return item
  }
  func rename(_ item: WorkItem, _ title: String) { update(item.id) { $0.title = title } }
  /// Moves a task with its subtasks to another project or group. It becomes a top-level task there.
  func assign(_ item: WorkItem, projectID: UUID?, groupID: UUID?) {
    var ids: Set<UUID> = [item.id]
    var queue = [item.id]
    while let id = queue.popLast() {
      for child in children(id) where ids.insert(child.id).inserted { queue.append(child.id) }
    }
    let group = groupID ?? project(projectID)?.groups.first?.id
    var copy = data
    for i in copy.tasks.indices where ids.contains(copy.tasks[i].id) {
      copy.tasks[i].projectID = projectID
      copy.tasks[i].groupID = group
      if copy.tasks[i].id == item.id { copy.tasks[i].parentID = nil }
    }
    data = copy
  }
  func delete(_ item: WorkItem) {
    var ids: Set<UUID> = [item.id]
    while true {
      let count = ids.count
      for t in data.tasks where t.parentID.map(ids.contains) == true { ids.insert(t.id) }
      if ids.count == count { break }
    }
    if let current, ids.contains(current.id) {
      checkpoint()
      data.session = nil
    }
    removed = data.tasks.enumerated().filter { ids.contains($0.element.id) }.map {
      ($0.offset, $0.element)
    }
    var copy = data
    copy.tasks.removeAll { ids.contains($0.id) }
    copy.hiddenReminders.formUnion(removed.compactMap(\.1.reminderID))
    data = copy
  }
  func undoDelete() {
    data.hiddenReminders.subtract(removed.compactMap(\.1.reminderID))
    for (i, t) in removed { data.tasks.insert(t, at: min(i, data.tasks.count)) }
    removed = []
  }
  func indent(_ item: WorkItem) {
    guard let t = task(item.id),
      let previous = data.tasks.prefix(while: { $0.id != t.id }).last(where: {
        $0.groupID == t.groupID && $0.parentID == t.parentID && $0.projectID == t.projectID
      })
    else { return }
    update(t.id) { $0.parentID = previous.id }
  }
  func outdent(_ item: WorkItem) {
    guard let parent = task(task(item.id)?.parentID),
      let i = data.tasks.firstIndex(where: { $0.id == item.id })
    else { return }
    var tasks = data.tasks
    var t = tasks.remove(at: i)
    t.parentID = parent.parentID
    t.touched = clock.read()
    tasks.insert(t, at: tasks.firstIndex { $0.id == parent.id }! + 1)
    data.tasks = tasks
  }
  /// Removes the project with its tasks and notes. A running session on it is ended first.
  func deleteProject(_ id: UUID) {
    if let current, current.projectID == id {
      checkpoint()
      data.session = nil
    }
    if let last = lastCompleted, last.projectID == id { lastCompleted = nil }
    removed.removeAll { $0.1.projectID == id }
    var copy = data
    let gone = Set(copy.tasks.filter { $0.projectID == id }.map(\.id))
    copy.hiddenReminders.formUnion(
      copy.tasks.filter { gone.contains($0.id) }.compactMap(\.reminderID))
    copy.projects.removeAll { $0.id == id }
    copy.tasks.removeAll { gone.contains($0.id) }
    copy.log.removeAll { gone.contains($0.taskID) }
    copy.notes.removeAll { $0.projectID == id }
    if screen == .project(id) { screen = .overview }
    data = copy
  }
  func addNote(_ text: String, projectID: UUID? = nil) {
    data.notes.append(Note(text: text, projectID: projectID))
  }
  func deleteNote(_ note: Note) { data.notes.removeAll { $0.id == note.id } }
}
