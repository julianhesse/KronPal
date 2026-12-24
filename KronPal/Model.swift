import Foundation
import Observation

enum Screen: Hashable {
  case overview, inbox, focus
  case project(UUID)
}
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
struct WorkItem: Codable, Identifiable, Equatable {
  var id = UUID()
  var title: String
  var projectID: UUID?
  var groupID: UUID?
  var parentID: UUID?
  static let defaultEstimate = 30
  var estimate = defaultEstimate
  var start: Date?
  var duration: Int?
  var deadline: Date?
  var done = false
  var touched: Date
  var reminderID: String?
  /// The Apple Reminders list it came from.
  var listID: String?
  var minutes: Int { duration ?? estimate }

  /// Repeats an edit on this task. Fields the edit left alone keep what they have now, so changes
  /// made elsewhere in the meantime survive.
  mutating func apply(from old: WorkItem, to new: WorkItem) {
    func take<T: Equatable>(_ field: WritableKeyPath<WorkItem, T>) {
      if old[keyPath: field] != new[keyPath: field] { self[keyPath: field] = new[keyPath: field] }
    }
    take(\.title)
    take(\.projectID)
    take(\.groupID)
    take(\.parentID)
    take(\.estimate)
    take(\.start)
    take(\.duration)
    take(\.deadline)
    take(\.done)
    take(\.touched)
    take(\.reminderID)
    take(\.listID)
  }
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
  var calendarID: String?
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
  /// Subtask picked by hand. Without one, the first open subtask is next.
  var stepID: UUID?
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
  /// Multiplies how fast a list scrolls while something is dragged near its edge.
  var dragScrollSpeed = 1.0
  /// Plays a note when a task is completed.
  var sounds = true
  /// Which set of sounds plays.
  var soundStyle = SoundStyle.marimba
  /// Minutes of focus between two reminders that the timer runs. Nil for none.
  var reminderInterval: Int?
  var reminderSound = ReminderSound.standard
  var dismissed: Set<Date> = []
  var sync = SyncSettings()
  var assistant = AssistantSettings()
  /// Reminders deleted here only. They stay in Apple Reminders but are not imported again.
  var hiddenReminders: Set<String> = []
}
extension Journal {
  private enum OldKeys: String, CodingKey { case syncEnabled }
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    projects = try c.decode([Project].self, forKey: .projects)
    tasks = try c.decode([WorkItem].self, forKey: .tasks)
    events = try c.decode([Appointment].self, forKey: .events)
    notes = try c.decode([Note].self, forKey: .notes)
    log = try c.decode([Entry].self, forKey: .log)
    session = try c.decodeIfPresent(Session.self, forKey: .session)
    openMinute = try c.decode(Int.self, forKey: .openMinute)
    closeMinute = try c.decode(Int.self, forKey: .closeMinute)
    dragScrollSpeed = try c.decodeIfPresent(Double.self, forKey: .dragScrollSpeed) ?? 1
    sounds = try c.decodeIfPresent(Bool.self, forKey: .sounds) ?? true
    // A set from a newer version falls back to the default.
    soundStyle =
      try c.decodeIfPresent(String.self, forKey: .soundStyle).flatMap(SoundStyle.init) ?? .marimba
    reminderInterval = try c.decodeIfPresent(Int.self, forKey: .reminderInterval)
      .flatMap { $0 > 0 ? $0 : nil }
    reminderSound =
      try c.decodeIfPresent(String.self, forKey: .reminderSound).flatMap(ReminderSound.init)
      ?? .standard
    dismissed = try c.decode(Set<Date>.self, forKey: .dismissed)
    hiddenReminders = try c.decode(Set<String>.self, forKey: .hiddenReminders)
    assistant =
      try c.decodeIfPresent(AssistantSettings.self, forKey: .assistant) ?? AssistantSettings()
    if let saved = try c.decodeIfPresent(SyncSettings.self, forKey: .sync) {
      sync = saved
    } else if try decoder.container(keyedBy: OldKeys.self)
      .decodeIfPresent(Bool.self, forKey: .syncEnabled) == true
    {
      // Older versions had one switch for both apps.
      sync.enabled = Set(SyncKind.allCases)
    }
  }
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
      if !holdsSaving { save() }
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
  @ObservationIgnored private var holdsSaving = false
  /// False for demos and tests, and when the saved data could not be read.
  var isSaved: Bool { file != nil }
  var errorMessage: String?
  var service: any CalendarService
  var lastCompleted: WorkItem?
  var history = UndoHistory()
  /// Shown for a moment when a whole group or project is finished.
  var celebration: Celebration?
  /// A new task whose title is still being typed. It is not saved before that is finished.
  @ObservationIgnored var draftID: UUID?
  /// Runs when the user completes a task, wherever they did it.
  @ObservationIgnored var onComplete: (WorkItem, Celebration?) -> Void = { _, _ in }
  /// Runs each time another stretch of focus is over while the timer keeps running.
  @ObservationIgnored var onReminder: () -> Void = {}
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
    let before = elapsed
    now = date
    if running, let minutes = data.reminderInterval {
      // Counts focused time, so pauses do not bring the next reminder closer.
      let stretch = Double(minutes) * 60
      if floor(elapsed / stretch) > floor(before / stretch) { onReminder() }
    }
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
  /// Writes several changes to disk together. False when they could not be saved.
  func savingOnce(_ change: () -> Void) -> Bool {
    holdsSaving = true
    change()
    holdsSaving = false
    return save()
  }
  @discardableResult func save() -> Bool {
    guard let file else { return true }
    do {
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      var saved = data
      if let draftID { saved.tasks.removeAll { $0.id == draftID } }
      try JSONEncoder().encode(saved).write(to: file, options: .atomic)
      return true
    } catch {
      errorMessage = error.localizedDescription
      return false
    }
  }
  var today: Date { calendar.startOfDay(for: now) }
  func day(_ offset: Int, from date: Date? = nil) -> Date {
    calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: date ?? now))!
  }
  func task(_ id: UUID?) -> WorkItem? { data.tasks.first { $0.id == id } }
  func project(_ id: UUID?) -> Project? { data.projects.first { $0.id == id } }
  func children(_ id: UUID) -> [WorkItem] { data.tasks.filter { $0.parentID == id } }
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
    undoable(item.done ? "Reopen" : "Complete") {
      update(item.id) {
        $0.done.toggle()
        $0.touched = now
      }
    }
    if let changed = task(item.id) {
      if changed.done {
        let finished = celebration(for: changed)
        if let finished { celebration = finished }
        onComplete(changed, finished)
      } else {
        celebration = nil
      }
      syncCompletion(changed)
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
  func rename(_ item: WorkItem, _ title: String) {
    undoable("Rename") { update(item.id) { $0.title = title } }
  }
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
    undoable("Delete") {
      var copy = data
      copy.hiddenReminders.formUnion(
        copy.tasks.filter { ids.contains($0.id) }.compactMap(\.reminderID))
      copy.tasks.removeAll { ids.contains($0.id) }
      data = copy
    }
  }
  func indent(_ item: WorkItem) {
    guard let t = task(item.id),
      let previous = data.tasks.prefix(while: { $0.id != t.id }).last(where: {
        $0.groupID == t.groupID && $0.parentID == t.parentID && $0.projectID == t.projectID
          && settled($0) == settled(t)
      })
    else { return }
    // Among the subtasks it comes last, where it was on screen.
    undoable("Indent") { place(t.id, at: DropMark(item: .task(previous.id), edge: nil)) }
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
    undoable("Outdent") { data.tasks = tasks }
  }
  /// Removes the project with its tasks and notes. A running session on it is ended first.
  func deleteProject(_ id: UUID) {
    if let current, current.projectID == id {
      checkpoint()
      data.session = nil
    }
    if let last = lastCompleted, last.projectID == id { lastCompleted = nil }
    // Its tasks cannot come back without it.
    history = UndoHistory()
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
  func editNote(_ note: Note, _ text: String) {
    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty, clean != note.text,
      let i = data.notes.firstIndex(where: { $0.id == note.id })
    else { return }
    data.notes[i].text = clean
  }
  func deleteNote(_ note: Note) { data.notes.removeAll { $0.id == note.id } }
}
