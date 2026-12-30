import Foundation
import Observation

enum Screen: Hashable {
  case overview, inbox, search, focus
  case project(UUID)
}
nonisolated struct Project: Codable, Identifiable, Equatable {
  var id = UUID()
  var name: String
  var color: Hue
  var deadline: Date?
  /// When it was archived, nil while it is in use.
  var archived: Date?
  var groups: [TaskGroup] = [TaskGroup(name: "Tasks")]
}
nonisolated struct TaskGroup: Codable, Identifiable, Equatable {
  var id = UUID()
  var name: String
  var archived: Date?
}
nonisolated struct WorkItem: Codable, Identifiable, Equatable {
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
  private(set) var done = false
  var touched: Date
  /// Identifies the reminder on all devices.
  var reminderID: String?
  /// The Apple Reminders list it came from.
  var listID: String?
  var notes = ""
  /// Kept tidy, see `Tag`.
  var tags: [String] = []
  var important = false
  /// When it was done. Nil while it is open, and if nobody knows.
  private(set) var completed: Date?
  var minutes: Int { duration ?? estimate }

  mutating func setDone(_ done: Bool, at date: Date? = nil) {
    self.done = done
    // As exact as in the database, so it is still the same after loading it again.
    completed =
      done ? date.map { Date(timeIntervalSince1970: Double(DateFormat.milliseconds($0)) / 1000) } : nil
  }

  /// Takes back an edit. Unlike a new edit, it leaves alone what has changed again since. Fields that
  /// only make sense together are taken back together. The group can also differ because it follows a
  /// parent or was deleted, which is no edit of this task.
  mutating func revert(from edited: WorkItem, to old: WorkItem, groupFollows: Bool) {
    func take<T: Equatable>(_ field: WritableKeyPath<WorkItem, T>) {
      if self[keyPath: field] == edited[keyPath: field] {
        self[keyPath: field] = old[keyPath: field]
      }
    }
    if (projectID, parentID) == (edited.projectID, edited.parentID),
      groupFollows || groupID == edited.groupID,
      (old.projectID, old.groupID, old.parentID)
        != (edited.projectID, edited.groupID, edited.parentID)
    {
      (projectID, groupID, parentID) = (old.projectID, old.groupID, old.parentID)
    }
    if (start, duration) == (edited.start, edited.duration) {
      (start, duration) = (old.start, old.duration)
    }
    take(\.title)
    take(\.estimate)
    take(\.deadline)
    if (done, completed) == (edited.done, edited.completed) {
      (done, completed) = (old.done, old.completed)
    }
    take(\.touched)
    take(\.reminderID)
    take(\.listID)
    take(\.notes)
    take(\.important)
    tags = Tag.change(tags, from: edited.tags, to: old.tags)
  }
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
    if (old.done, old.completed) != (new.done, new.completed) {
      (done, completed) = (new.done, new.completed)
    }
    take(\.touched)
    take(\.reminderID)
    take(\.listID)
    take(\.important)
    tags = Tag.change(tags, from: old.tags, to: new.tags)
    if old.notes != new.notes {
      // Text written elsewhere in the meantime is worth more than a tidy note.
      let isLost = notes != old.notes && notes != new.notes && !notes.isEmpty
      notes = isLost ? TextEdits.join(new.notes, notes) : new.notes
    }
  }

  init(
    id: UUID = UUID(), title: String, projectID: UUID? = nil, groupID: UUID? = nil,
    parentID: UUID? = nil, estimate: Int = defaultEstimate, start: Date? = nil,
    duration: Int? = nil, deadline: Date? = nil, done: Bool = false, completed: Date? = nil,
    touched: Date, reminderID: String? = nil, listID: String? = nil, notes: String = "",
    tags: [String] = [], important: Bool = false
  ) {
    self.id = id
    self.title = title
    self.projectID = projectID
    self.groupID = groupID
    self.parentID = parentID
    self.estimate = estimate
    self.start = start
    self.duration = duration
    self.deadline = deadline
    self.touched = touched
    self.reminderID = reminderID
    self.listID = listID
    self.notes = notes
    self.tags = Tag.tidy(tags)
    self.important = important
    setDone(done, at: completed)
  }
}
nonisolated extension WorkItem {
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      id: try c.decode(UUID.self, forKey: .id), title: try c.decode(String.self, forKey: .title),
      projectID: try c.decodeIfPresent(UUID.self, forKey: .projectID),
      groupID: try c.decodeIfPresent(UUID.self, forKey: .groupID),
      parentID: try c.decodeIfPresent(UUID.self, forKey: .parentID),
      estimate: try c.decode(Int.self, forKey: .estimate),
      start: try c.decodeIfPresent(Date.self, forKey: .start),
      duration: try c.decodeIfPresent(Int.self, forKey: .duration),
      deadline: try c.decodeIfPresent(Date.self, forKey: .deadline),
      done: try c.decode(Bool.self, forKey: .done),
      completed: try c.decodeIfPresent(Date.self, forKey: .completed),
      touched: try c.decode(Date.self, forKey: .touched),
      reminderID: try c.decodeIfPresent(String.self, forKey: .reminderID),
      listID: try c.decodeIfPresent(String.self, forKey: .listID),
      // Files from before there was a database have none of these.
      notes: try c.decodeIfPresent(String.self, forKey: .notes) ?? "",
      tags: try c.decodeIfPresent([String].self, forKey: .tags) ?? [],
      important: try c.decodeIfPresent(Bool.self, forKey: .important) ?? false)
  }
}
nonisolated struct Appointment: Codable, Identifiable, Equatable {
  enum Kind: String, Codable { case event, travel, rest }
  var id = UUID()
  var title: String
  var start: Date
  var duration: Int
  var kind: Kind = .event
  var allDay = false
  var externalID: String?
  var calendarID: String?
  var details: EventDetails?
  /// Shown, but its time can still be planned.
  var isFree: Bool { details?.isFree == true }
  var end: Date { start.addingTimeInterval(Double(duration) * 60) }
}
/// What else is known about an event from Apple Calendar.
nonisolated enum EventAvailability: String, Codable { case tentative, unavailable }
nonisolated struct EventDetails: Codable, Equatable {
  /// Marked as free in Apple Calendar, such as a birthday or a holiday.
  var isFree: Bool?
  /// Neither free nor simply busy.
  var availability: EventAvailability?
  /// Where the time of the event belongs. Nil for all-day events and those that have the same time of
  /// day everywhere.
  var timeZone: String?
  var location: String?
  var notes: String?
  /// The link in its own field of Apple Calendar.
  var link: String?
  var repeats: EventRepeat?
  /// When Apple Calendar notifies on all devices, in minutes before the start.
  var alerts: [Int]?
  /// Alerts KronPal does not show, so that an event can come back with them: minutes after the start,
  /// and exact times.
  var lateAlerts: [Int]?
  var alertDates: [Date]?
  var hasGuests: Bool?
}
nonisolated struct Note: Codable, Identifiable, Equatable {
  var id = UUID()
  var text: String
  var projectID: UUID?
}
/// Time spent on a task, from one run of the timer or added by hand.
nonisolated struct Entry: Codable, Equatable, Identifiable {
  var id = UUID()
  var taskID: UUID
  var day: Date
  var seconds: Double
  /// Nil for time logged before this was saved.
  var start: Date?
  /// The countdown that logged it, so correcting it also corrects the timer. Nil when added by hand.
  var countdownID: UUID?
  /// Added or changed by hand, which wins over what any device logs by itself.
  var edited = false
  var end: Date? { start?.addingTimeInterval(seconds) }
}
nonisolated extension Entry {
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
    taskID = try c.decode(UUID.self, forKey: .taskID)
    day = try c.decode(Date.self, forKey: .day)
    seconds = try c.decode(Double.self, forKey: .seconds)
    start = try c.decodeIfPresent(Date.self, forKey: .start)
    countdownID = try c.decodeIfPresent(UUID.self, forKey: .countdownID)
    edited = try c.decodeIfPresent(Bool.self, forKey: .edited) ?? false
  }
}
nonisolated struct Session: Codable, Equatable {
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
  /// The device it was started or resumed on. Only that one can tell whether the user was away.
  var device: String?
  /// Tells this countdown from earlier ones of the same task. `elapsed` is the sum of its entries in
  /// the log. Nil if it is from before this was saved, then `elapsed` stands on its own.
  var id: UUID? = UUID()
}
nonisolated extension Session {
  /// Follows its entries, which can be corrected on any device.
  mutating func count(_ log: [Entry]) {
    if let id { elapsed = log.counted(in: id, of: taskID) }
  }
}
/// The timer of a task as it was when the task was finished.
nonisolated struct FinishedTimer {
  let session: Session
  let date: Date
}
/// Where the countdown of a task was when the user switched to another one.
nonisolated struct LeftTimer: Codable, Equatable {
  var planned: Double
  var elapsed: Double
  /// The estimate back then, as it can change in the meantime.
  var estimate: Int
  /// The same as in its session.
  var id: UUID?
  /// A short look at a task does not count. It starts with its full time again.
  var isWorthKeeping: Bool { elapsed >= 300 && elapsed > planned / 4 }
}
/// Everything the app works with. `Database` saves it, and the coding here only reads files from
/// before there was a database.
nonisolated struct Journal: Codable, Equatable {
  var projects: [Project] = []
  var tasks: [WorkItem] = []
  var events: [Appointment] = []
  var blocks: [TimeBlock] = []
  var habits: [Habit] = []
  /// When habits were done.
  var habitLog: [HabitEntry] = []
  var notes: [Note] = []
  var log: [Entry] = []
  var session: Session?
  /// Unfinished countdowns by task, on this device only.
  var left: [UUID: LeftTimer] = [:]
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
  /// Rings when a planned task is due and when the focus time is over.
  var alarms = true
  /// Without it, alarms are only seen.
  var alarmSounds = true
  var alarmSound = AlarmSound.standard
  /// Seconds until an unanswered alarm rings again. Nil to ring once.
  var alarmRepeat: Int? = 60
  /// Notifications from the system, which also arrive while KronPal is closed.
  var notifications = false
  var notifyTasks = true
  /// Minutes before an event starts. Nil for none.
  var notifyEvents: Int? = 10
  var notifyDeadlines = true
  /// Opens picture in picture when the user switches to another app.
  var autoPip = true
  var inboxOrder = TaskOrder.newest
  var searchOrder = TaskOrder.match
  var doneOrder = DoneOrder.latest
  var dismissed: Set<Date> = []
  var sync = SyncSettings()
  var assistant = AssistantSettings()
  /// Reminders deleted here only. They stay in Apple Reminders but are not imported again.
  var hiddenReminders: Set<String> = []
}
nonisolated extension Journal {
  /// Logs time. If another device already logged the same stretch, the longer one counts.
  mutating func add(_ entries: [Entry]) {
    for entry in entries {
      if let i = log.lastIndex(where: { $0.id == entry.id }) {
        if entry.seconds > log[i].seconds, !log[i].edited { log[i] = entry }
      } else {
        log.append(entry)
      }
    }
  }
  private enum OldKeys: String, CodingKey { case syncEnabled }
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    projects = try c.decode([Project].self, forKey: .projects)
    tasks = try c.decode([WorkItem].self, forKey: .tasks)
    events = try c.decode([Appointment].self, forKey: .events)
    blocks = try c.decodeIfPresent([TimeBlock].self, forKey: .blocks) ?? []
    // Habits came with the database, so these files have none.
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
    alarms = try c.decodeIfPresent(Bool.self, forKey: .alarms) ?? true
    alarmSounds = try c.decodeIfPresent(Bool.self, forKey: .alarmSounds) ?? true
    alarmSound =
      try c.decodeIfPresent(String.self, forKey: .alarmSound).flatMap(AlarmSound.init) ?? .standard
    if c.contains(.alarms) { alarmRepeat = try c.decodeIfPresent(Int.self, forKey: .alarmRepeat) }
    autoPip = try c.decodeIfPresent(Bool.self, forKey: .autoPip) ?? true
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

private struct TaskIndex {
  let byID: [UUID: WorkItem]
  let children: [UUID: [WorkItem]]
}

@Observable final class Store {
  var data: Journal {
    didSet {
      // The timer saves every minute, which has nothing to do with most of this. Arrays that did not
      // change share their storage, so comparing them takes no time.
      let sameTasks = data.tasks == oldValue.tasks
      if !sameTasks { taskIndex = nil }
      if !sameTasks || data.projects != oldValue.projects { tagCache = nil }
      if !sameTasks || data.events != oldValue.events || data.blocks != oldValue.blocks
        || data.projects != oldValue.projects
      {
        agendaCache = nil
      }
      if data.habits != oldValue.habits || data.habitLog != oldValue.habitLog { habitCache = nil }
      noticesChanged = true
      if holdsSaving { isUnsaved = true } else { save() }
    }
  }
  @ObservationIgnored var agendaCache: AgendaCache?
  /// Rebuilt when the log changes, so views never scan all of it.
  @ObservationIgnored var timeLogCache: TimeLog?
  @ObservationIgnored var habitCache: (day: Day, states: [UUID: HabitState])?
  @ObservationIgnored private var taskIndex: TaskIndex?
  @ObservationIgnored var tagCache: (draft: UUID?, tags: [TagCount])?
  @ObservationIgnored let searchIndex = SearchIndex()
  var screen: Screen = .overview
  private(set) var now: Date {
    didSet {
      guard now < minute || now.timeIntervalSince(minute) >= 60 else { return }
      minute = calendar.dateInterval(of: .minute, for: now)!.start
      let day = calendar.startOfDay(for: now)
      if day != today { today = day }
    }
  }
  private(set) var minute: Date
  private(set) var today: Date
  private(set) var calendar: Calendar
  let clock: AppClock
  @ObservationIgnored let database: Database?
  @ObservationIgnored private var holdsSaving = false
  @ObservationIgnored private var isUnsaved = false
  /// False for demos and tests, and when the saved data could not be read.
  var isSaved: Bool { database != nil }
  private(set) var storageError: String?
  var errorMessage: String?
  var backupError: String?
  let openFolder = OpenFolder()
  /// Runs after each successful save.
  @ObservationIgnored var onSave: () -> Void = {}
  var service: any CalendarService
  /// Counts loads from Apple's apps and changes made there from here, to notice outdated answers.
  @ObservationIgnored var loads: [SyncKind: Int] = [:]
  @ObservationIgnored var writes: [SyncKind: Int] = [:]
  /// A change to a repeating event, waiting for which ones are meant.
  var eventQuestion: EventChange?
  /// An undo that would remove the later times of a repeating event, until the user agrees.
  var seriesUndo: EventChange?
  var lastCompleted: WorkItem?
  /// Timers of tasks that were finished in focus, to go on with when one is reopened.
  @ObservationIgnored var finishedTimers: [UUID: FinishedTimer] = [:]
  /// Where Focus looks for tasks. Nil until something was started or picked there.
  var focusPlace: FocusPlace?
  /// Shows the tasks to pick from in Focus while the timer goes on.
  var choosing = false
  /// A time block the calendar should scroll to and open.
  var revealed: UUID?
  var history = UndoHistory()
  /// What the Search screen looks for.
  var search = TaskSearch()
  /// A task its project should select and scroll to.
  var located: UUID?
  /// Shown for a moment when a whole group or project is finished.
  var celebration: Celebration?
  /// A new task whose title is still being typed. It is not saved before that is finished.
  @ObservationIgnored var draftID: UUID?
  /// Runs when the user completes a task, wherever they did it.
  @ObservationIgnored var onComplete: (WorkItem, Celebration?) -> Void = { _, _ in }
  /// Runs each time another stretch of focus is over while the timer keeps running.
  @ObservationIgnored var onReminder: () -> Void = {}
  /// The alarm waiting for an answer.
  var alarm: Alarm?
  /// Something changed since the notifications were last compared with the plan.
  @ObservationIgnored var noticesChanged = true
  /// Hands all of them to the system again, such as after the user allowed them.
  @ObservationIgnored var noticesReset = false
  @ObservationIgnored var alarmMemory = AlarmMemory()
  /// Runs with true each time the alarm rings, and with false when it is over.
  @ObservationIgnored var onAlarm: (Bool) -> Void = { _ in }
  init(
    data: Journal = Journal(), clock: AppClock = AppClock(), calendar: Calendar = .current,
    file: URL? = nil, legacy: URL? = nil, service: any CalendarService
  ) {
    self.clock = clock
    self.calendar = calendar
    let date = clock.read()
    self.now = date
    self.minute = calendar.dateInterval(of: .minute, for: date)!.start
    self.today = calendar.startOfDay(for: date)
    self.service = service
    var initial = data
    var database: Database?
    if let file {
      do {
        let opened = try Database(file, legacy: legacy, calendar: calendar, now: clock.read)
        initial = try opened.load()
        database = opened
      } catch {
        storageError =
          "Could not load your data. Saving is disabled to protect the original file. "
          + error.localizedDescription
      }
    }
    self.database = database
    self.lastErasure = calendar.startOfDay(for: date)
    self.data = initial
    self.seen = initial.session?.seen ?? initial.session?.since ?? now
    backUp()
    tick()
  }
  /// False while the timer was started on another device.
  var ownsTimer: Bool { data.session?.device.map { $0 == database?.device } ?? true }
  /// The day of the last backup.
  @ObservationIgnored var lastBackup: Date?
  @ObservationIgnored var nextBackup = Date.distantPast
  /// The day text of old deletions was last erased. Opening the database does it as well.
  @ObservationIgnored private var lastErasure: Date?
  /// Gaps longer than this are not counted until the user confirms them.
  static let awayLimit: Double = 600
  @ObservationIgnored private var seen = Date.distantPast
  func tick() {
    let date = clock.read()
    if running, ownsTimer, date.timeIntervalSince(seen) > Self.awayLimit { stepAway(at: seen) }
    seen = date
    let before = elapsed
    now = date
    if running, let minutes = data.reminderInterval {
      // Counts focused time, so pauses do not bring the next reminder closer.
      let stretch = Double(minutes) * 60
      if floor(elapsed / stretch) > floor(before / stretch) { onReminder() }
    }
    if running, ownsTimer, date.timeIntervalSince(data.session?.seen ?? .distantPast) >= 60 {
      data.session?.seen = date
    }
    if lastBackup != today, now >= nextBackup { backUp() }
    if lastErasure != today {
      lastErasure = today
      try? database?.eraseOldDeletions()
    }
  }
  /// Saves the time up to the gap and holds the timer until the user answers.
  private func stepAway(at date: Date) {
    guard var s = data.session, let since = s.since else { return }
    let start = max(since, date)
    now = start
    var next = data
    log(&s, in: &next)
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
      s.device = database?.device
    }
    data.session = s
  }
  /// Writes several changes to disk together. Nested calls are saved with the outermost one.
  func savingTogether<T>(_ change: () -> T) -> T {
    guard !holdsSaving else { return change() }
    holdsSaving = true
    let result = change()
    holdsSaving = false
    if isUnsaved {
      isUnsaved = false
      save()
    }
    return result
  }
  @discardableResult func save() -> Bool {
    guard commit(data) else { return false }
    if database != nil { onSave() }
    return true
  }
  func commit(_ journal: Journal, replaced: Set<UUID> = []) -> Bool {
    // A failed load disables saving for the rest of the session.
    guard let database else { return storageError == nil }
    do {
      try database.commit(withoutDraft(journal), replaced: replaced)
      storageError = nil
      return true
    } catch {
      storageError = "Could not save your changes. " + error.localizedDescription
      return false
    }
  }
  func day(_ offset: Int, from date: Date? = nil) -> Date {
    let start = date.map { calendar.startOfDay(for: $0) } ?? today
    return calendar.date(byAdding: .day, value: offset, to: start)!
  }
  func task(_ id: UUID?) -> WorkItem? { id.flatMap { indexedTasks().byID[$0] } }
  func project(_ id: UUID?) -> Project? { data.projects.first { $0.id == id } }
  func children(_ id: UUID) -> [WorkItem] { indexedTasks().children[id] ?? [] }
  /// Built once per change, as every row of an outline looks for its subtasks and parents.
  private func indexedTasks() -> TaskIndex {
    let tasks = data.tasks  // Read first so views keep observing the data when the cache is warm.
    if let taskIndex { return taskIndex }
    let result = TaskIndex(
      byID: Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
      children: Dictionary(grouping: tasks.filter { $0.parentID != nil }, by: { $0.parentID! }))
    taskIndex = result
    return result
  }
  var current: WorkItem? { task(data.session?.taskID) }
  var running: Bool { data.session?.since != nil }
  var live: Double { data.session?.since.map { max(0, now.timeIntervalSince($0)) } ?? 0 }
  var elapsed: Double {
    guard let session = data.session else { return 0 }
    // Another device may have logged a part of the running time already, which is counted then.
    return session.elapsed
      + (session.id == nil ? live : liveEntries.reduce(0) { $0 + $1.seconds })
  }
  var planned: Double { data.session?.planned ?? 0 }
  var remaining: Double { planned - elapsed }
  var fraction: Double { planned > 0 ? max(0, remaining / planned) : 0 }
  var timerText: String {
    let n = Int(ceil(abs(remaining)))
    return (remaining < 0 ? "+" : "") + String(format: "%02d:%02d", n / 60, n % 60)
  }
  func start(_ item: WorkItem) {
    guard let item = task(item.id), !item.done, !data.archive.contains(item) else { return }
    choosing = false
    if focusPlace?.covers(item) != true { focusPlace = place(of: item) }
    if current?.id == item.id {
      resume()
      return
    }
    savingTogether {
      checkpoint()
      lastCompleted = nil
      finishedTimers[item.id] = nil
      var next = data
      next.left = next.left.filter { task($0.key)?.done == false }
      if let current, let session = next.session {
        let timer = LeftTimer(
          planned: session.planned, elapsed: session.elapsed, estimate: current.estimate,
          id: session.id)
        next.left[current.id] = timer.isWorthKeeping ? timer : nil
      }
      var session = Session(
        taskID: item.id, planned: Double(item.estimate) * 60, since: now, seen: now,
        device: database?.device)
      if let timer = next.left.removeValue(forKey: item.id) {
        session.planned = max(0, timer.planned + Double(item.estimate - timer.estimate) * 60)
        session.elapsed = timer.elapsed
        session.id = timer.id
      }
      next.session = session
      data = next
      update(item.id) { $0.touched = now }
    }
    // An answer to the last time it was over says nothing about this time.
    alarmMemory.silent = alarmMemory.silent.filter { $0.key.taskID != item.id || $0.key.isStart }
    // Going on with one whose time is over is an answer already.
    settleTimeUp()
  }
  /// Moves the time since then into the log, unless it was already deleted on another device.
  func log(_ session: inout Session, in journal: inout Journal, until limit: Date? = nil) {
    let new = entries(until: limit)
    journal.add(new.filter { database?.isDeleted($0) != true })
    session.elapsed += new.reduce(0) { $0 + $1.seconds }
    session.count(journal.log)
  }
  /// The time since the timer was started or last saved, split by day.
  func entries(until limit: Date? = nil) -> [Entry] {
    guard let s = data.session, let since = s.since else { return [] }
    func id(_ start: Date) -> UUID {
      // Two devices that log the same stretch create the same entry, so it counts once.
      UUID(stable: "time:\(s.taskID.uuidString):\(DateFormat.milliseconds(start))")
    }
    // Entries from another device can arrive before its timer. Then the last one goes on.
    let first = calendar.startOfDay(for: since)
    let logged = timeLog.days.prefix { $0.day >= first }.flatMap(\.slices).map(\.entry).filter {
      guard let start = $0.start, start > since, let countdown = s.id else { return false }
      return $0.countdownID == countdown && $0.taskID == s.taskID && $0.id == id(start)
    }
    var cursor = logged.compactMap(\.start).max() ?? since
    let limit = limit ?? now
    var result: [Entry] = []
    while cursor < limit {
      let end = min(day(1, from: cursor), limit)
      result.append(
        Entry(
          id: id(cursor),
          taskID: s.taskID, day: calendar.startOfDay(for: cursor),
          seconds: end.timeIntervalSince(cursor), start: cursor, countdownID: s.id))
      cursor = end
    }
    return result
  }
  func checkpoint(pause: Bool = false) {
    tick()
    guard var s = data.session, let since = s.since else { return }
    var next = data
    log(&s, in: &next)
    s.since = pause ? nil : max(since, now)
    s.seen = now
    next.session = s
    data = next
  }
  /// Ends the timer because its task is done. Reopening the task brings it back.
  func finishSession() {
    checkpoint()
    if let session = data.session {
      finishedTimers[session.taskID] = FinishedTimer(session: session, date: now)
    }
    data.session = nil
  }
  /// Tasks can also be reopened elsewhere, or by a new day. Their old timers are over then.
  func forgetReopenedTimers() {
    finishedTimers = finishedTimers.filter { task($0.key).map(ticked) == true }
  }
  /// Brings the timers of these tasks back if they are open again. The time in between does not
  /// count. While another timer is there, theirs waits until the task is started.
  func reopenTimers(_ ids: Set<UUID>) {
    for id in ids {
      guard let timer = finishedTimers[id], let item = task(id), !ticked(item),
        !data.archive.contains(item)
      else { continue }
      finishedTimers[id] = nil
      guard current?.id != id else { continue }
      var session = timer.session
      session.count(data.log)
      if current != nil {
        data.left[id] = LeftTimer(
          planned: session.planned, elapsed: session.elapsed, estimate: item.estimate,
          id: session.id)
        continue
      }
      tick()
      // Later on, the user is hardly still working on it.
      let goesOn = session.since != nil && now.timeIntervalSince(timer.date) < 300
      session.since = goesOn ? now : nil
      session.seen = now
      session.awaySince = nil
      session.device = database?.device
      data.session = session
      settleTimeUp()
    }
  }
  func pause() {
    checkpoint(pause: true)
    settleAlarm()
  }
  func resume() {
    tick()
    guard !running, var s = data.session else { return }
    s.since = now
    s.seen = now
    s.awaySince = nil
    s.device = database?.device
    data.session = s
  }
  /// Saves what is still being typed and the time so far. A timer from another device keeps running
  /// there.
  func quit() {
    finishEditing()
    if ownsTimer { checkpoint() }
  }
  /// What saves the edits in the editors on screen.
  @ObservationIgnored var editors: [UUID: () -> Void] = [:]
  func finishEditing() { for finish in Array(editors.values) { finish() } }
  /// The editors for details of a task that is there already. Undo and delete could take the task
  /// away from under them, so they save first. A title that is being typed goes on.
  @ObservationIgnored var detailEditors: [UUID: () -> Void] = [:]
  func finishDetails() { for finish in Array(detailEditors.values) { finish() } }
  /// Follows the user to another time zone. Days are midnights there, so everything is read again.
  func use(_ new: Calendar) {
    guard new.timeZone != calendar.timeZone else { return }
    finishEditing()
    finishDraft("")
    if ownsTimer { checkpoint() }
    if let database {
      guard save() else { return }
      do {
        let next = try database.load(in: new)
        calendar = new
        show(next)
      } catch {
        errorMessage = error.localizedDescription
        return
      }
    } else {
      calendar = new
    }
    (timeLogCache, agendaCache, habitCache) = (nil, nil, nil)
    minute = calendar.dateInterval(of: .minute, for: now)!.start
    today = calendar.startOfDay(for: now)
  }
  func toggleTimer() { if running { pause() } else { resume() } }
  func adjust(_ minutes: Int) {
    tick()
    let delta = Double(minutes) * 60
    let change = max(-max(0, remaining), delta)
    data.session?.planned += change
    settleTimeUp()
  }
  func invested(_ id: UUID, on date: Date? = nil) -> Double {
    let day = date.map { calendar.startOfDay(for: $0) }
    let days = timeLog.totals[id]
    let saved = day.map { days?[$0] ?? 0 } ?? days?.values.reduce(0, +) ?? 0
    guard data.session?.taskID == id else { return saved }
    return liveSlices.filter { day == nil || $0.day == day }.reduce(saved) { $0 + $1.seconds }
  }
  func complete() { if let current { toggleDone(current) } }
  func toggleDone(_ item: WorkItem) {
    guard let item = task(item.id) else { return }
    tick()
    if data.left[item.id] != nil { data.left[item.id] = nil }
    let wasFocused = current?.id == item.id
    if wasFocused {
      finishSession()
      lastCompleted = item
    } else if !ticked(item) {
      // What is left from an earlier time says nothing about this one.
      finishedTimers[item.id] = nil
    }
    if let habit = habit(item) {
      // Finishing another round on the same day never takes the first one back.
      if habit.doneToday, !wasFocused {
        uncheck(item)
        reopenTimers([item.id])
      } else {
        checkOff(item)
      }
      settleAlarm()
      return
    }
    undoable(item.done ? "Reopen" : "Complete") {
      update(item.id) {
        $0.setDone(!$0.done, at: now)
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
        reopenTimers([changed.id])
        forgetCompleted()
      }
      syncCompletion(changed)
    }
    settleAlarm()
  }
  func update(_ id: UUID, _ change: (inout WorkItem) -> Void) {
    guard let i = data.tasks.firstIndex(where: { $0.id == id }) else { return }
    let current = data.tasks[i]
    var copy = current
    change(&copy)
    // A list may have been turned on while a title or draft was being edited.
    if isSyncedReminder(current) {
      copy.title = current.title
      copy.deadline = current.deadline
      if copy == current { return }
    }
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
      groupID: parent?.groupID ?? groupID ?? project(pid)?.mainGroup?.id, parentID: parentID,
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
    let group = groupID ?? project(projectID)?.mainGroup?.id
    var copy = data
    for i in copy.tasks.indices where ids.contains(copy.tasks[i].id) {
      copy.tasks[i].projectID = projectID
      copy.tasks[i].groupID = group
      if copy.tasks[i].id == item.id { copy.tasks[i].parentID = nil }
    }
    data = copy
  }
  func delete(_ item: WorkItem) {
    finishDetails()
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
      if let draftID, ids.contains(draftID) { self.draftID = nil }
      var copy = data
      copy.hiddenReminders.formUnion(
        copy.tasks.filter { ids.contains($0.id) }.compactMap(\.reminderID))
      copy.tasks.removeAll { ids.contains($0.id) }
      copy.habits.removeAll { ids.contains($0.taskID) }
      copy.habitLog.removeAll { ids.contains($0.taskID) }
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
    // Restored later, its tasks have what was typed last.
    finishEditing()
    let isCurrent = current?.projectID == id
    if isCurrent { checkpoint() }
    // What could not be saved could not be restored either, so then the project stays.
    guard save() else { return }
    if isCurrent { data.session = nil }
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
    copy.habits.removeAll { gone.contains($0.taskID) }
    copy.habitLog.removeAll { gone.contains($0.taskID) }
    copy.notes.removeAll { $0.projectID == id }
    copy.blocks.removeAll { $0.projectID == id }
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
