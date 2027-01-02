import Foundation
import Observation

enum Screen: Hashable {
  case overview, inbox, search, focus
  case project(UUID)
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
      if data != oldValue { isUnsaved = true }
      if !holdsSaving { save() }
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
  let storageURL: URL?
  let locked: Bool
  var database: Database?
  var settingsTab = "General"
  @ObservationIgnored private var holdsSaving = false
  @ObservationIgnored private(set) var isUnsaved = false
  /// False for demos and tests, and when the saved data could not be read.
  var isSaved: Bool { database != nil }
  private(set) var storageError: String?
  var errorMessage: String?
  /// What went wrong with the last sync of each app. The next one that works clears it.
  var syncErrors: [SyncKind: String] = [:]
  /// Apps that are connected, but that macOS does not let KronPal read any more.
  var noAccess: Set<SyncKind> = [] { didSet { noticesChanged = true } }
  /// Those among them whose banner was closed. Settings still tells.
  var toldNoAccess: Set<SyncKind> = []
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
  /// What was typed for it. Nil when it was only moved or deleted.
  @ObservationIgnored var questionDraft: EventDraft?
  /// Edits of events that failed to save, the oldest first.
  var unsavedEvents: [UnsavedEvent] = []
  /// One of them the calendar should open again.
  var reopenedEvent: UUID?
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
    file: URL? = nil, legacy: URL? = nil, locked: Bool = true, service: any CalendarService
  ) {
    storageURL = file
    self.locked = locked
    self.clock = clock
    self.calendar = calendar
    let date = clock.read()
    self.now = date
    self.minute = calendar.dateInterval(of: .minute, for: date)!.start
    self.today = calendar.startOfDay(for: date)
    self.service = service
    var initial = data
    var database: Database?
    if !locked {
      storageError =
        "KronPal couldn’t lock the data folder. Saving and restoring are disabled. "
        + "Check write access or choose a drive that supports file locking."
    } else if let file {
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
  /// True where the app does not run while its screen is off.
  static var sleepsWhileWorking: Bool {
    #if os(macOS)
      false
    #else
      true
    #endif
  }
  @ObservationIgnored private var seen = Date.distantPast
  func tick() {
    let date = clock.read()
    if running, ownsTimer, date.timeIntervalSince(seen) > Self.awayLimit, let start = awayStart(date) {
      stepAway(at: start)
    }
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
  /// When the user may have stopped working, as nobody was there since. iPhone and Apple Watch stop
  /// apps whenever the screen is off, so there it only counts once the planned time is long over.
  private func awayStart(_ date: Date) -> Date? {
    guard Self.sleepsWhileWorking else { return seen }
    guard let since = data.session?.since else { return nil }
    // `now` is still the moment the app was last awake.
    let end = max(seen, since + planned - (elapsed - live))
    return date.timeIntervalSince(end) > Self.awayLimit ? end : nil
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
  /// Tries to open the data again when that failed at launch, such as before the first unlock.
  func reopen() {
    guard database == nil, locked, let storageURL else { return }
    do {
      let opened = try Database(storageURL, calendar: calendar, now: clock.read)
      let loaded = try opened.load()
      database = opened
      storageError = nil
      seen = loaded.session?.seen ?? loaded.session?.since ?? clock.read()
      show(loaded)
      tick()
    } catch {
      storageError =
        "Could not load your data. Saving is disabled to protect the original file. "
        + error.localizedDescription
    }
  }
  /// Writes several changes to disk together. Nested calls are saved with the outermost one.
  func savingTogether<T>(_ change: () -> T) -> T {
    guard !holdsSaving else { return change() }
    holdsSaving = true
    let result = change()
    holdsSaving = false
    if isUnsaved { save() }
    return result
  }
  @discardableResult func save() -> Bool {
    guard commit(data) else { return false }
    isUnsaved = false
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
    // Where the clocks change at midnight, a day can begin at 1:00, but the next one does not.
    return calendar.startOfDay(for: calendar.date(byAdding: .day, value: offset, to: start)!)
  }
  func task(_ id: UUID?) -> WorkItem? { id.flatMap { indexedTasks().byID[$0] } }
  func project(_ id: UUID?) -> Project? { data.projects.first { $0.id == id } }
  func children(_ id: UUID) -> [WorkItem] { indexedTasks().children[id] ?? [] }
  /// Built once per change, as every row of an outline looks for its subtasks and parents.
  private func indexedTasks() -> TaskIndex {
    let tasks = data.tasks  // Read first so views keep observing the data when the cache is warm.
    if let taskIndex { return taskIndex }
    let result = TaskIndex(
      byID: Dictionary(firstWins: tasks.map { ($0.id, $0) }),
      children: Dictionary(grouping: tasks.filter { $0.parentID != nil }, by: { $0.parentID! }))
    taskIndex = result
    return result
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
}
