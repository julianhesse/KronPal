import Foundation

/// Rows of all synced tables, in order. Used by the database, exported files and backups alike.
typealias Rows = [String: [Row]]

/// A group with the project it belongs to, as groups have a table of their own.
nonisolated struct OwnedGroup: Equatable {
  var group: TaskGroup
  var projectID: UUID
}

nonisolated extension DateFormat {
  private func text(_ value: String?) -> Value { value.map(Value.text) ?? .null }
  private func text(_ value: UUID?) -> Value { text(value?.uuidString) }
  private func moment(_ value: Date?) -> Value { text(value.map(Self.instant)) }

  func row(_ p: Project) -> Row {
    Row(
      id: p.id.uuidString,
      values: [
        "name": .text(p.name), "color": .text(p.color.rawValue),
        "deadline": text(p.deadline.map(deadline)), "archived_at": moment(p.archived),
      ])
  }
  func row(_ g: OwnedGroup) -> Row {
    Row(
      id: g.group.id.uuidString,
      values: [
        "project_id": text(g.projectID), "name": .text(g.group.name),
        "archived_at": moment(g.group.archived),
      ])
  }
  func row(_ t: WorkItem) -> Row {
    Row(
      id: t.id.uuidString,
      values: [
        "title": .text(t.title), "project_id": text(t.projectID), "group_id": text(t.groupID),
        "parent_id": text(t.parentID), "estimate_minutes": .int(t.estimate),
        "planned_start": moment(t.start), "planned_minutes": t.duration.map(Value.int) ?? .null,
        "deadline": text(t.deadline.map(deadline)), "done": .bool(t.done),
        "last_touched": moment(t.touched), "reminder_key": text(t.reminderID),
        "reminder_list_id": text(t.listID), "notes": t.notes.isEmpty ? .null : .text(t.notes),
        "important": .bool(t.important), "completed_at": moment(t.completed),
      ])
  }
  func row(_ t: OwnedTag) -> Row {
    Row(id: t.id.uuidString, values: ["task_id": text(t.taskID), "name": .text(t.name)])
  }
  func row(_ e: Appointment) -> Row {
    Row(
      id: e.id.uuidString,
      values: [
        "title": .text(e.title), "start": moment(e.start), "minutes": .int(e.duration),
        "kind": .text(e.kind.rawValue), "all_day": .bool(e.allDay),
      ])
  }
  func row(_ b: TimeBlock) -> Row {
    Row(
      id: b.id.uuidString,
      values: [
        "project_id": text(b.projectID), "group_id": text(b.groupID), "start": moment(b.start),
        "minutes": .int(b.duration),
      ])
  }
  func row(_ h: Habit) -> Row {
    var values = ["task_id": text(h.taskID), "since": .text(h.since.text)]
    switch h.rhythm {
    case .after(let count, let unit):
      values["every"] = .int(count)
      values["unit"] = .text(unit.rawValue)
    case .on(let days):
      let names = days.sorted().map { Rhythm.weekdays[$0 - 1] }
      values["weekdays"] = .text(names.joined(separator: ","))
    }
    // Complete, so that switching to the other kind empties the fields of the first one.
    for name in ["every", "unit", "weekdays"] where values[name] == nil { values[name] = .null }
    return Row(id: h.id.uuidString, values: values)
  }
  func row(_ e: HabitEntry) -> Row {
    Row(id: e.id.uuidString, values: ["task_id": text(e.taskID), "day": .text(e.day.text)])
  }
  func row(_ n: Note) -> Row {
    Row(id: n.id.uuidString, values: ["text": .text(n.text), "project_id": text(n.projectID)])
  }
  func row(_ e: Entry) -> Row {
    Row(
      id: e.id.uuidString,
      values: [
        "task_id": text(e.taskID), "day": .text(day(e.day)), "started_at": moment(e.start),
        "seconds": .real(e.seconds), "countdown_id": text(e.countdownID),
        "edited": e.edited ? .bool(true) : .null,
      ])
  }
  func row(_ s: Session) -> Row {
    Row(
      id: "timer",
      values: [
        "task_id": text(s.taskID), "step_id": text(s.stepID), "planned_seconds": .real(s.planned),
        "elapsed_seconds": .real(s.elapsed), "running_since": moment(s.since),
        "away_since": moment(s.awaySince), "device_id": text(s.device),
        "countdown_id": text(s.id),
      ])
  }
}

nonisolated extension Rhythm {
  /// Nil when the row has no rhythm this version knows.
  init?(_ row: Row) {
    if let unit = row["unit"].text.flatMap(Unit.init), let every = row["every"].int {
      self = .after(min(max(1, every), Self.longest), unit)
    } else if let text = row["weekdays"].text, let days = Self.days(text) {
      self = .on(days)
    } else {
      return nil
    }
  }
  /// Reads weekdays such as "mon,thu". Nil if one of them does not exist.
  static func days(_ text: String) -> Set<Int>? {
    let names = text.lowercased().split(separator: ",")
      .map { $0.trimmingCharacters(in: .whitespaces) }
    let days = names.compactMap { weekdays.firstIndex(of: $0) }.map { $0 + 1 }
    return days.isEmpty || days.count != names.count ? nil : Set(days)
  }
}

nonisolated extension Journal {
  var ownedGroups: [OwnedGroup] {
    projects.flatMap { p in p.groups.map { OwnedGroup(group: $0, projectID: p.id) } }
  }
  /// Settings that follow the user to other devices.
  var settings: [Row] {
    [
      ("open_minute", "\(openMinute)"), ("close_minute", "\(closeMinute)"),
      ("sounds", "\(sounds)"), ("sound_style", soundStyle.rawValue),
      ("reminder_interval", reminderInterval.map { "\($0)" }),
      ("reminder_sound", reminderSound.rawValue), ("inbox_order", inboxOrder.rawValue),
      ("search_order", searchOrder.rawValue), ("done_order", doneOrder.rawValue),
      ("alarms", "\(alarms)"), ("alarm_sounds", "\(alarmSounds)"),
      ("alarm_sound", alarmSound.rawValue), ("alarm_repeat", "\(alarmRepeat ?? 0)"),
      ("auto_pip", "\(autoPip)"), ("notifications", "\(notifications)"),
      ("notify_tasks", "\(notifyTasks)"), ("notify_deadlines", "\(notifyDeadlines)"),
      ("notify_events", notifyEvents.map { "\($0)" } ?? "never"),
    ].map { Row(id: $0, values: ["value": $1.map(Value.text) ?? .null]) }
  }

  func rows(_ format: DateFormat) -> Rows {
    [
      "project": projects.map(format.row), "task_group": ownedGroups.map(format.row),
      "task": tasks.map(format.row), "task_tag": ownedTags.map(format.row),
      "event": events.filter { $0.externalID == nil }.map(format.row),
      "time_block": blocks.map(format.row),
      "habit": habits.map(format.row), "habit_entry": habitLog.map(format.row),
      "note": notes.map(format.row), "time_entry": log.map(format.row),
      "timer": session.map { [format.row($0)] } ?? [], "setting": settings,
      "dismissed_day": Set(dismissed.map(format.day)).sorted().map { Row(id: $0, values: [:]) },
      "hidden_reminder": hiddenReminders.sorted().map { Row(id: $0, values: [:]) },
    ]
  }

  /// The same data as it comes back from the database, with impossible values corrected.
  func cleaned(_ format: DateFormat) -> Journal {
    var copy = Journal(rows(format), format)
    copy.events += events.filter { $0.externalID != nil }
    copy.sync = sync
    copy.assistant = assistant
    copy.dragScrollSpeed = dragScrollSpeed
    copy.left = left
    copy.session?.seen = session?.seen
    copy.endFinishedSession()
    return copy
  }
  /// A finished task starts with its full time if it is opened again.
  mutating func forgetFinishedCountdowns() {
    guard !left.isEmpty else { return }
    for task in tasks where task.done { left[task.id] = nil }
  }
  mutating func endFinishedSession() {
    forgetFinishedCountdowns()
    guard let id = session?.taskID else { return }
    if let task = tasks.first(where: { $0.id == id }), !archive.hides(task), !task.done { return }
    session = nil
  }

  /// Reads rows leniently: whatever is missing or unknown falls back to a default.
  init(_ rows: Rows, _ format: DateFormat) {
    self.init()
    func list<T>(_ table: Table, _ make: (UUID, Row) -> T?) -> [T] {
      (rows[table.name] ?? []).compactMap { row in
        UUID(uuidString: row.id).flatMap { make($0, row) }
      }
    }
    func id(_ value: Value) -> UUID? { value.text.flatMap(UUID.init) }
    func local(_ value: Value) -> Date? { value.text.flatMap(format.local) }
    func moment(_ value: Value) -> Date? { value.text.flatMap(DateFormat.instant) }

    let groups = Dictionary(
      grouping: list(Schema.group) { key, row in
        id(row["project_id"]).map {
          OwnedGroup(
            group: TaskGroup(
              id: key, name: row["name"].text ?? "", archived: moment(row["archived_at"])),
            projectID: $0)
        }
      }, by: \.projectID)
    projects = list(Schema.project) { key, row in
      Project(
        id: key, name: row["name"].text ?? "",
        color: Hue(rawValue: row["color"].text ?? "blue"), deadline: local(row["deadline"]),
        archived: moment(row["archived_at"]),
        // Two devices can each remove a different group, which leaves none.
        groups: groups[key]?.map(\.group)
          ?? [TaskGroup(id: UUID(stable: "group:\(key.uuidString)"), name: "Tasks")])
    }
    let tags = Dictionary(
      grouping: list(Schema.tag) { _, row in
        id(row["task_id"]).map { OwnedTag(taskID: $0, name: row["name"].text ?? "") }
      }, by: \.taskID)
    tasks = list(Schema.task) { key, row in
      WorkItem(
        id: key, title: row["title"].text ?? "", projectID: id(row["project_id"]),
        groupID: id(row["group_id"]), parentID: id(row["parent_id"]),
        estimate: max(1, row["estimate_minutes"].int ?? WorkItem.defaultEstimate),
        start: moment(row["planned_start"]),
        duration: row["planned_minutes"].int.map { max(1, $0) },
        deadline: local(row["deadline"]), done: row["done"].bool ?? false,
        completed: moment(row["completed_at"]),
        touched: moment(row["last_touched"]) ?? .distantPast, reminderID: row["reminder_key"].text,
        listID: row["reminder_list_id"].text, notes: row["notes"].text ?? "",
        tags: tags[key]?.map(\.name) ?? [], important: row["important"].bool ?? false)
    }
    events = list(Schema.event) { key, row in
      moment(row["start"]).map {
        Appointment(
          id: key, title: row["title"].text ?? "", start: $0,
          duration: max(0, row["minutes"].int ?? 0),
          kind: row["kind"].text.flatMap(Appointment.Kind.init) ?? .event,
          allDay: row["all_day"].bool ?? false)
      }
    }
    blocks = list(Schema.block) { key, row in
      guard let project = id(row["project_id"]), let start = moment(row["start"]) else { return nil }
      return TimeBlock(
        id: key, projectID: project, groupID: id(row["group_id"]), start: start,
        duration: max(1, row["minutes"].int ?? TimeBlock.defaultLength))
    }
    habits = list(Schema.habit) { _, row in
      guard let task = id(row["task_id"]), let rhythm = Rhythm(row),
        let since = row["since"].text.flatMap(Day.init)
      else { return nil }
      return Habit(taskID: task, rhythm: rhythm, since: since)
    }
    habitLog = list(Schema.habitEntry) { _, row in
      guard let task = id(row["task_id"]), let day = row["day"].text.flatMap(Day.init) else {
        return nil
      }
      return HabitEntry(taskID: task, day: day)
    }
    notes = list(Schema.note) { key, row in
      Note(id: key, text: row["text"].text ?? "", projectID: id(row["project_id"]))
    }
    var days: [String: Date] = [:]
    log = list(Schema.time) { key, row in
      guard let task = id(row["task_id"]), let text = row["day"].text,
        let day = days[text] ?? format.local(text)
      else { return nil }
      days[text] = day
      return Entry(
        id: key, taskID: task, day: day, seconds: row["seconds"].real ?? 0,
        start: moment(row["started_at"]), countdownID: id(row["countdown_id"]),
        edited: row["edited"].bool ?? false)
    }
    session = rows["timer"]?.first.flatMap { row in
      id(row["task_id"]).map {
        Session(
          taskID: $0, planned: row["planned_seconds"].real ?? 0,
          elapsed: row["elapsed_seconds"].real ?? 0, since: moment(row["running_since"]),
          awaySince: moment(row["away_since"]), stepID: id(row["step_id"]),
          device: row["device_id"].text, id: id(row["countdown_id"]))
      }
    }
    dismissed = Set((rows["dismissed_day"] ?? []).compactMap { format.local($0.id) })
    hiddenReminders = Set((rows["hidden_reminder"] ?? []).map(\.id))

    let saved = Dictionary(
      (rows["setting"] ?? []).map { ($0.id, $0["value"].text) }, uniquingKeysWith: { $1 })
    func setting(_ key: String) -> String? { saved[key] ?? nil }
    func minute(_ key: String) -> Int? {
      // The end of the day has no time of day, so it counts as the last minute.
      setting(key).flatMap { Int($0) }.flatMap { (0...1440).contains($0) ? min($0, 1439) : nil }
    }
    let (open, close) = (minute("open_minute") ?? openMinute, minute("close_minute") ?? closeMinute)
    // Start and end are separate fields, so two devices can combine to an impossible day.
    if open < close { (openMinute, closeMinute) = (open, close) }
    sounds = setting("sounds").flatMap { Bool($0) } ?? sounds
    soundStyle = setting("sound_style").flatMap(SoundStyle.init) ?? soundStyle
    reminderInterval = setting("reminder_interval").flatMap { Int($0) }.flatMap {
      $0 > 0 ? $0 : nil
    }
    reminderSound = setting("reminder_sound").flatMap(ReminderSound.init) ?? reminderSound
    inboxOrder = setting("inbox_order").flatMap(TaskOrder.init) ?? inboxOrder
    searchOrder = setting("search_order").flatMap(TaskOrder.init) ?? searchOrder
    doneOrder = setting("done_order").flatMap(DoneOrder.init) ?? doneOrder
    alarms = setting("alarms").flatMap { Bool($0) } ?? alarms
    alarmSounds = setting("alarm_sounds").flatMap { Bool($0) } ?? alarmSounds
    alarmSound = setting("alarm_sound").flatMap(AlarmSound.init) ?? alarmSound
    // Zero is saved for ringing once, as a missing value stands for the default.
    if let delay = setting("alarm_repeat").flatMap({ Int($0) }) {
      alarmRepeat = delay > 0 ? delay : nil
    }
    autoPip = setting("auto_pip").flatMap { Bool($0) } ?? autoPip
    notifications = setting("notifications").flatMap { Bool($0) } ?? notifications
    notifyTasks = setting("notify_tasks").flatMap { Bool($0) } ?? notifyTasks
    notifyDeadlines = setting("notify_deadlines").flatMap { Bool($0) } ?? notifyDeadlines
    if let lead = setting("notify_events") {
      notifyEvents = lead == "never" ? nil : Int(lead).flatMap { $0 >= 0 ? $0 : nil } ?? notifyEvents
    }
    repair()
  }

  /// Makes sure nothing disappears when devices made changes that do not fit together, such as
  /// adding a task to a project that was deleted elsewhere. Every device gets the same result, so
  /// nothing of this is saved, and a restored project gets its tasks back.
  mutating func repair() {
    let owners = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let index = Dictionary(
      tasks.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
    for i in tasks.indices where tasks[i].parentID.map({ index[$0] == nil }) == true {
      tasks[i].parentID = nil
    }
    // Two tasks moved into each other: one of them comes back to the top.
    var state = [Int](repeating: 0, count: tasks.count)
    for i in tasks.indices {
      var path: [Int] = []
      var next: Int? = i
      while let n = next, state[n] == 0 {
        state[n] = 1
        path.append(n)
        next = tasks[n].parentID.flatMap { index[$0] }
      }
      if let n = next, state[n] == 1, let begin = path.firstIndex(of: n),
        let top = path[begin...].min(by: { tasks[$0].id.uuidString < tasks[$1].id.uuidString })
      {
        tasks[top].parentID = nil
      }
      for n in path { state[n] = 2 }
    }
    placeSubtasks()
    countTimeOnce()
    session?.count(log)
    var repeating: Set<UUID> = []
    habits.removeAll { index[$0.taskID] == nil || !repeating.insert($0.taskID).inserted }
    var entries: Set<UUID> = []
    habitLog.removeAll { index[$0.taskID] == nil || !entries.insert($0.id).inserted }
    blocks.removeAll { owners[$0.projectID] == nil }
    for i in blocks.indices {
      guard let group = blocks[i].groupID, let owner = owners[blocks[i].projectID],
        !owner.groups.contains(where: { $0.id == group })
      else { continue }
      // Where the tasks of a removed group go, too.
      blocks[i].groupID = owner.mainGroup?.id
    }
    for i in notes.indices where notes[i].projectID.map({ owners[$0] == nil }) == true {
      notes[i].projectID = nil
    }
  }

  /// Subtasks are always where their task is.
  mutating func placeSubtasks() {
    let owners = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let index = Dictionary(
      tasks.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
    var placed = Set<Int>()
    for i in tasks.indices {
      var path = [i]
      while !placed.contains(path.last!), let parent = tasks[path.last!].parentID,
        let above = index[parent]
      {
        path.append(above)
      }
      let top = path.last!
      if placed.insert(top).inserted {
        if let owner = tasks[top].projectID.flatMap({ owners[$0] }) {
          if !owner.groups.contains(where: { $0.id == tasks[top].groupID }) {
            tasks[top].groupID = owner.mainGroup?.id
          }
        } else {
          tasks[top].projectID = nil
          tasks[top].groupID = nil
        }
      }
      for n in path.dropLast() {
        placed.insert(n)
        tasks[n].projectID = tasks[top].projectID
        tasks[n].groupID = tasks[top].groupID
      }
    }
  }

  /// Two devices can log the same stretch of work when they do not know of each other's pauses.
  /// Time entered by hand may overlap.
  private mutating func countTimeOnce() {
    let order = log.indices.filter { log[$0].start != nil && !log[$0].edited }.sorted {
      (log[$0].start!, log[$0].id.uuidString) < (log[$1].start!, log[$1].id.uuidString)
    }
    var ends: [UUID: Date] = [:]
    for i in order {
      let start = log[i].start!
      let end = start.addingTimeInterval(log[i].seconds)
      let counted = ends[log[i].taskID] ?? .distantPast
      // Saved times are rounded to milliseconds.
      if counted.timeIntervalSince(start) > 0.01 {
        log[i].seconds = max(0, end.timeIntervalSince(counted))
        log[i].start = min(counted, end)
      }
      ends[log[i].taskID] = max(counted, end)
    }
  }
}
