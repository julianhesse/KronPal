import Foundation

nonisolated struct Note: Codable, Identifiable, Equatable {
  var id = UUID()
  var text: String
  var projectID: UUID?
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
  /// Takes out tasks with their habits. The time logged on them stays.
  mutating func remove(_ ids: Set<UUID>) {
    hiddenReminders.formUnion(tasks.filter { ids.contains($0.id) }.compactMap(\.reminderID))
    tasks.removeAll { ids.contains($0.id) }
    habits.removeAll { ids.contains($0.taskID) }
    habitLog.removeAll { ids.contains($0.taskID) }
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
