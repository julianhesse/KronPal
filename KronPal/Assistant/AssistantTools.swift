import Foundation

/// What AI apps may do. Kept per journal and off until the user turns it on.
nonisolated struct AssistantSettings: Codable, Equatable {
  var enabled = false
  /// When off, events only show up as busy time without their name.
  var eventNames = false
  /// When off, notes only show up as existing.
  var taskNotes = false
}
nonisolated extension AssistantSettings {
  /// A setting that is missing, because it is newer than the file, must not reset the others.
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
    eventNames = try c.decodeIfPresent(Bool.self, forKey: .eventNames) ?? false
    taskNotes = try c.decodeIfPresent(Bool.self, forKey: .taskNotes) ?? false
  }
}

struct AssistantError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

/// Runs the tools an AI app can call. All input is checked before anything changes, so a request
/// is applied as a whole or not at all, and each one is a single undo step.
struct AssistantTools {
  typealias JSON = [String: Any]
  let store: Store
  private let dates: AssistantDates
  init(store: Store) {
    self.store = store
    dates = AssistantDates(calendar: store.calendar)
  }

  func call(_ name: String, _ arguments: JSON) throws -> JSON {
    guard store.data.assistant.enabled else {
      throw AssistantError(
        "AI access is turned off. The user can turn it on in KronPal under Settings > AI.")
    }
    if let schema = AssistantCatalog.schema(of: name) {
      try AssistantInput.checkNames(in: arguments, against: schema)
    }
    store.tick()
    let input = AssistantInput(arguments)
    var result: JSON
    switch name {
    case "list_projects": result = projects()
    case "list_tasks": result = try tasks(input)
    case "get_agenda": result = try agenda(input)
    case "create_tasks": result = try create(input)
    case "schedule_tasks": result = try schedule(input)
    default: throw AssistantError("Unknown tool: \(name)")
    }
    result["now"] = dates.time(store.now)
    result["time_zone"] = store.calendar.timeZone.identifier
    return result
  }

  // MARK: Reading

  private func projects() -> JSON {
    let list = store.activeProjects.map { p -> JSON in
      let progress = store.progress(p, without: store.draftID)
      var json: JSON = [
        "id": p.id.uuidString, "name": p.name,
        "groups": p.groups.map { ["id": $0.id.uuidString, "name": $0.name] },
        "tasks": progress.total, "tasks_done": progress.done,
        "estimated_minutes": progress.estimate, "logged_minutes": Int(progress.invested / 60),
      ]
      json["deadline"] = p.deadline.map(dates.day)
      json["minutes_per_day_until_deadline"] = progress.pace
      return json
    }
    return ["projects": list, "tags": store.tags.map(\.name)]
  }

  private func tasks(_ input: AssistantInput) throws -> JSON {
    let project = try input.id("project_id")
    if let project { try check(project) }
    let status = try input.string("status") ?? "open"
    guard ["open", "done", "all"].contains(status) else {
      throw AssistantError("status must be open, done or all.")
    }
    let unscheduled = try input.bool("unscheduled_only") ?? false
    let attention = try input.bool("needs_attention_only") ?? false
    let flagged = attention ? Set(store.attention.map(\.id)) : []
    let search = try input.string("search") ?? ""
    let tag = try input.string("tag").map { Tag.key(Tag.clean($0) ?? "") }
    let wantsNotes = try input.bool("include_notes") ?? false
    let sharesNotes = store.data.assistant.taskNotes
    let limit = try input.int("limit", in: 1...500) ?? 200
    let archive = store.data.archive
    let found = store.data.tasks.filter { t in
      t.id != store.draftID && !archive.contains(t) && (project == nil || t.projectID == project)
        && (status == "all" || t.done == (status == "done"))
        && (!unscheduled || t.start == nil) && (!attention || flagged.contains(t.id))
        && (tag == nil || t.tags.contains { Tag.key($0) == tag })
        && (search.isEmpty || t.title.localizedStandardContains(search)
          || t.tags.contains { $0.localizedStandardContains(search) }
          // A hit would already say something about notes that are not shared.
          || sharesNotes && t.notes.localizedStandardContains(search))
    }
    let list = found.prefix(limit).map { task -> JSON in
      var json = json(task)
      if wantsNotes, sharesNotes, !task.notes.isEmpty { json["notes"] = task.notes }
      return json
    }
    var result: JSON = ["tasks": list, "total": found.count]
    if wantsNotes, !sharesNotes {
      result["notes"] = [
        "The user does not share task notes. They can change that in KronPal under Settings > AI."
      ]
    }
    return result
  }

  private func agenda(_ input: AssistantInput) throws -> JSON {
    let from = try input.string("from").map { try dates.parseDay($0, "from") } ?? store.today
    let count = try input.int("days", in: 1...31) ?? 7
    let days = (0..<count).map { offset -> JSON in
      let date = store.day(offset, from: from)
      let capacity = store.capacity(on: date, without: store.draftID)
      var json: JSON = [
        "date": dates.day(date),
        "items": store.agenda(on: date).filter { $0.id != store.draftID }.map(json),
        "planned_minutes": capacity.minutes, "recommended_max_minutes": capacity.limit,
      ]
      let loaded = store.connected(.calendar) ? store.data.sync.eventsUntil : nil
      if store.day(1, from: date) <= loaded ?? .distantFuture {
        json["free"] = free(on: date).map {
          [
            "start": dates.time($0.start), "end": dates.time($0.end),
            "minutes": Int($0.duration / 60),
          ] as JSON
        }
      }
      return json
    }
    var result: JSON = ["days": days]
    var notes: [String] = []
    if !store.connected(.calendar) {
      notes.append(
        "Apple Calendar is not connected, so KronPal does not know the user's events there. Free "
          + "slots may be taken. The user can connect it in KronPal under Settings > Calendar.")
    } else if !store.service.authorized(.calendar) {
      // Events from before then are still there.
      notes.append(
        "KronPal is no longer allowed to read Apple Calendar, so events may be missing or outdated "
          + "and free slots may be taken. The user can allow it in System Settings > Privacy & "
          + "Security > Calendars.")
    }
    if days.contains(where: { $0["free"] == nil }) {
      notes.append(
        "Days without free slots listed are too far ahead. Their calendar events are not loaded yet.")
    }
    if !notes.isEmpty { result["notes"] = notes }
    return result
  }

  func free(on date: Date) -> [DateInterval] {
    store.free(on: date, except: store.draftID)
  }

  // MARK: Changing

  /// Names the step so that the Edit menu tells it from what the user did.
  private func undoable(_ name: String, _ change: () -> Void) {
    store.undoable("AI: " + name, change)
  }

  /// Most tasks one request may create, counting subtasks.
  static let createLimit = 200
  private static let overlapLimit = 10
  static let titleLimit = 300
  static let notesLimit = 10_000
  static let tagLimit = 20

  private struct Draft {
    var title: String
    var project: UUID?, group: UUID?, parent: UUID?
    var estimate: Int
    var start: Date?, deadline: Date?
    var notes = "", tags: [String] = [], important = false
    var subtasks: [Draft] = []
    var count: Int { subtasks.reduce(1) { $0 + $1.count } }
  }

  private func create(_ input: AssistantInput) throws -> JSON {
    let drafts = try input.objects("tasks", in: 1...100).map { try draft($0) }
    let count = drafts.reduce(0) { $0 + $1.count }
    guard count <= Self.createLimit else {
      throw AssistantError(
        "Create at most \(Self.createLimit) tasks at once, counting subtasks.")
    }
    var created: [UUID] = []
    func add(_ draft: Draft, to parent: UUID?) {
      let item = store.addTask(
        draft.title, projectID: draft.project, groupID: draft.group, parentID: parent,
        estimate: draft.estimate, start: draft.start, deadline: draft.deadline)
      created.append(item.id)
      store.update(item.id) {
        $0.notes = draft.notes
        $0.tags = store.known(draft.tags)
        $0.important = draft.important
      }
      for subtask in draft.subtasks { add(subtask, to: item.id) }
    }
    undoable(count == 1 ? "Add Task" : "Add \(count) Tasks") {
      for draft in drafts { add(draft, to: draft.parent) }
    }
    return changed("created", created)
  }

  private func draft(_ input: AssistantInput, nested: Bool = false) throws -> Draft {
    // Titles are a single line, as when typing them.
    let title = (try input.string("title") ?? "").components(separatedBy: .newlines)
      .joined(separator: " ").trimmingCharacters(in: .whitespaces)
    guard !title.isEmpty else { throw AssistantError("Every task needs a title.") }
    guard title.count <= Self.titleLimit else {
      throw AssistantError(
        "title can have at most \(Self.titleLimit) characters. Put the details in notes.")
    }
    var draft = Draft(
      title: title,
      estimate: try input.int("estimate_minutes", in: 1...1440) ?? WorkItem.defaultEstimate,
      start: try input.string("start").map { try dates.parseTime($0, "start") },
      deadline: try input.string("deadline").map { try dates.parseDay($0, "deadline") })
    draft.notes = (try input.string("notes") ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard draft.notes.count <= Self.notesLimit else {
      throw AssistantError("notes can have at most \(Self.notesLimit) characters.")
    }
    draft.tags = try input.strings("tags", in: 0...Self.tagLimit)
    for tag in draft.tags where Tag.split(tag).count != 1 || tag.count > Tag.longest {
      throw AssistantError(
        "Each tag must be a name without commas, with at most \(Tag.longest) characters.")
    }
    draft.important = try input.bool("important") ?? false
    guard !nested else { return draft }
    draft.project = try input.id("project_id")
    draft.group = try input.id("group_id")
    draft.parent = try input.id("parent_id")
    if let id = draft.parent {
      guard let parent = task(id) else { throw unknown("task", id) }
      try check(parent)
      guard draft.project == nil, draft.group == nil else {
        throw AssistantError("Leave out project_id and group_id when parent_id is set.")
      }
    }
    if let id = draft.project { try check(id) }
    if let id = draft.group {
      guard let owner = store.data.projects.first(where: { $0.groups.contains { $0.id == id } })
      else { throw unknown("group", id) }
      guard draft.project == nil || draft.project == owner.id else {
        throw AssistantError("The group \(id.uuidString) belongs to a different project.")
      }
      guard !store.data.archive.contains(owner.id, id) else { throw archived("group", id) }
      draft.project = owner.id
    }
    draft.subtasks = try input.objects("subtasks", in: 0...50).map {
      try self.draft($0, nested: true)
    }
    return draft
  }

  private func schedule(_ input: AssistantInput) throws -> JSON {
    let changes = try input.objects("changes", in: 1...100).map {
      change -> (id: UUID, start: Date?, minutes: Int?) in
      guard let id = try change.id("task_id") else { throw AssistantError("task_id is missing.") }
      guard let task = task(id) else { throw unknown("task", id) }
      try check(task)
      guard !task.done else { throw AssistantError("\"\(task.title)\" is already done.") }
      guard change.has("start") else {
        throw AssistantError("start is missing. Use null to take a task off the calendar.")
      }
      let start = try change.string("start").map { try dates.parseTime($0, "start") }
      return (id, start, try change.int("minutes", in: 1...1440))
    }
    guard Set(changes.map(\.id)).count == changes.count else {
      throw AssistantError("Each task can only appear once per request.")
    }
    undoable(changes.count == 1 ? "Schedule Task" : "Schedule \(changes.count) Tasks") {
      for change in changes {
        store.update(change.id) {
          $0.start = change.start
          if change.start == nil {
            $0.duration = nil
          } else if let minutes = change.minutes {
            $0.duration = minutes == $0.estimate ? nil : minutes
          }
        }
      }
    }
    return changed("updated", changes.map(\.id))
  }

  /// The tasks as they are now, with gentle notes about the plan. Notes never block a change.
  private func changed(_ key: String, _ ids: [UUID]) -> JSON {
    let items = ids.compactMap { store.task($0) }
    var notes: [String] = []
    if store.storageError != nil {
      notes.append(
        "KronPal shows this change but could not save it to disk. Tell the user, and do not repeat "
          + "the change.")
    }
    var overlaps = 0
    for item in items {
      guard let start = item.start else { continue }
      let end = start.adding(minutes: item.minutes)
      if start < store.now { notes.append("\"\(item.title)\" starts in the past.") }
      if let deadline = item.deadline, start >= store.day(1, from: deadline) {
        notes.append("\"\(item.title)\" is planned after its deadline.")
      }
      var seen: Set<UUID> = [item.id]
      for other in store.agenda(on: start) + store.agenda(on: end)
      where other.start < end && other.end > start && other.id != store.draftID
        && seen.insert(other.id).inserted
      {
        guard other.takesTime else { continue }
        // Subtasks are often planned inside their parent's block.
        if case .task(let t) = other, t.parentID == item.id || item.parentID == t.id { continue }
        // Time set aside is there to be filled.
        if case .block(let block, _) = other, block.covers(item) { continue }
        overlaps += 1
        guard overlaps <= Self.overlapLimit else { continue }
        notes.append(
          "\"\(item.title)\" overlaps \"\(name(other))\" "
            + "(\(dates.time(other.start)) to \(dates.time(other.end))).")
      }
    }
    if overlaps > Self.overlapLimit {
      notes.append("There are \(overlaps - Self.overlapLimit) more overlaps.")
    }
    for day in Set(items.compactMap(\.start).map { store.day(0, from: $0) }).sorted() {
      let capacity = store.capacity(on: day, without: store.draftID)
      guard capacity.over else { continue }
      notes.append(
        "\(dates.day(day)) now has \(capacity.minutes) planned minutes, above the recommended "
          + "\(capacity.limit). This is allowed. Gently suggest keeping some time free.")
    }
    var result: JSON = [key: items.map(json)]
    if !notes.isEmpty { result["notes"] = notes }
    return result
  }

  // MARK: Output

  /// One that is still being typed in the outline does not exist for the AI yet.
  private func task(_ id: UUID) -> WorkItem? { id == store.draftID ? nil : store.task(id) }
  private func check(_ project: UUID) throws {
    guard let found = store.project(project) else { throw unknown("project", project) }
    guard found.archived == nil else { throw archived("project", project) }
  }
  private func check(_ task: WorkItem) throws {
    if store.data.archive.contains(task) {
      throw AssistantError("\"\(task.title)\" is archived. The user can restore it in KronPal.")
    }
  }
  private func archived(_ kind: String, _ id: UUID) -> AssistantError {
    AssistantError(
      "The \(kind) \(id.uuidString) is archived. The user can restore it in KronPal.")
  }
  private func unknown(_ kind: String, _ id: UUID) -> AssistantError {
    AssistantError("There is no \(kind) with the id \(id.uuidString).")
  }
  private func name(_ item: AgendaItem) -> String {
    switch item {
    case .task(let t): t.title
    case .event(let e): store.data.assistant.eventNames ? e.title : "Busy"
    case .block(_, let name): name
    }
  }
  private func json(_ t: WorkItem) -> JSON {
    var json: JSON = [
      "id": t.id.uuidString, "title": t.title, "estimate_minutes": t.estimate, "done": t.done,
      "logged_minutes": Int(store.invested(t.id) / 60),
    ]
    json["project_id"] = t.projectID?.uuidString
    json["group_id"] = t.groupID?.uuidString
    json["parent_id"] = t.parentID?.uuidString
    json["deadline"] = t.deadline.map(dates.day)
    json["completed_at"] = t.completed.map(dates.time)
    if t.important { json["important"] = true }
    if !t.tags.isEmpty { json["tags"] = t.tags }
    // The text is private, so only list_tasks adds it, and only if the user allows it.
    if !t.notes.isEmpty { json["has_notes"] = true }
    if let start = t.start {
      json["start"] = dates.time(start)
      json["scheduled_minutes"] = t.minutes
    }
    if let habit = store.habit(t) {
      json["repeats"] = habit.rhythm.text
      json["next_due"] = habit.due.text
      json["last_done"] = habit.last?.text
      json["health_percent"] = Int((habit.health * 100).rounded())
      json["consistency"] = habit.consistency
    }
    if store.overdue(t) { json["overdue"] = true }
    if store.current?.id == t.id { json["in_focus"] = true }
    return json
  }
  private func json(_ item: AgendaItem) -> JSON {
    var json: JSON = [
      "title": name(item), "start": dates.time(item.start), "end": dates.time(item.end),
    ]
    switch item {
    case .task(let t):
      json["type"] = "task"
      json["task_id"] = t.id.uuidString
      json["done"] = t.done
    case .event(let e):
      json["type"] = "event"
      if e.allDay { json["all_day"] = true }
      if e.isFree { json["free"] = true }
    case .block(let b, _):
      json["type"] = "project_time"
      json["project_id"] = b.projectID.uuidString
      json["group_id"] = b.groupID?.uuidString
    }
    return json
  }
}

/// Reads arguments and explains what is wrong, so the AI can correct itself.
struct AssistantInput {
  private let values: [String: Any]
  init(_ values: [String: Any]) { self.values = values }

  /// Refuses fields a tool does not have, rather than silently dropping what the AI asked for.
  static func checkNames(in value: Any, against schema: [String: Any]) throws {
    if let object = value as? [String: Any], let known = schema["properties"] as? [String: Any] {
      for (key, child) in object.sorted(by: { $0.key < $1.key }) {
        guard let field = known[key] as? [String: Any] else {
          throw AssistantError("\(key) is not a known field here.")
        }
        try checkNames(in: child, against: field)
      }
    } else if let list = value as? [Any], let items = schema["items"] as? [String: Any] {
      for item in list { try checkNames(in: item, against: items) }
    }
  }
  func has(_ key: String) -> Bool { values[key] != nil }
  private func value<T>(_ key: String, _ kind: String, as type: T.Type) throws -> T? {
    guard let value = values[key], !(value is NSNull) else { return nil }
    // Foundation also reads true as 1 and 1 as true.
    let isBool = (value as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
    guard let typed = value as? T, isBool == (T.self == Bool.self) else {
      throw AssistantError("\(key) must be \(kind).")
    }
    return typed
  }
  func string(_ key: String) throws -> String? { try value(key, "text", as: String.self) }
  func bool(_ key: String) throws -> Bool? { try value(key, "true or false", as: Bool.self) }
  func int(_ key: String, in range: ClosedRange<Int>) throws -> Int? {
    guard let number = try value(key, "a whole number", as: Int.self) else { return nil }
    guard range.contains(number) else {
      throw AssistantError("\(key) must be from \(range.lowerBound) to \(range.upperBound).")
    }
    return number
  }
  func id(_ key: String) throws -> UUID? {
    guard let text = try string(key) else { return nil }
    guard let id = UUID(uuidString: text) else {
      throw AssistantError("\(key) must be an id returned by another tool.")
    }
    return id
  }
  func strings(_ key: String, in range: ClosedRange<Int>) throws -> [String] {
    let list = try value(key, "a list of texts", as: [String].self) ?? []
    guard range.contains(list.count) else {
      throw AssistantError(
        "\(key) must have \(range.lowerBound) to \(range.upperBound) entries.")
    }
    return list
  }
  func objects(_ key: String, in range: ClosedRange<Int>) throws -> [AssistantInput] {
    let list = try value(key, "a list of objects", as: [[String: Any]].self) ?? []
    guard range.contains(list.count) else {
      throw AssistantError(
        "\(key) must have \(range.lowerBound) to \(range.upperBound) entries.")
    }
    return list.map { AssistantInput($0) }
  }
}

/// Times are local to the user, such as 2026-12-24T14:00, because that is how plans are made.
struct AssistantDates {
  private let calendar: Calendar
  private let times: DateFormatter, days: DateFormatter
  init(calendar: Calendar) {
    self.calendar = calendar
    times = Self.formatter("yyyy-MM-dd'T'HH:mm", calendar)
    days = Self.formatter("yyyy-MM-dd", calendar)
  }

  private static func formatter(_ format: String, _ calendar: Calendar) -> DateFormatter {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.calendar = Calendar(identifier: .gregorian)
    f.timeZone = calendar.timeZone
    f.isLenient = false
    f.dateFormat = format
    return f
  }
  func time(_ date: Date) -> String { times.string(from: date) }
  func day(_ date: Date) -> String { days.string(from: date) }
  func parseDay(_ text: String, _ key: String) throws -> Date {
    guard text.count == 10, let date = days.date(from: text) else {
      throw AssistantError("\(key) must be a date like 2026-12-24.")
    }
    return calendar.startOfDay(for: date)
  }
  func parseTime(_ text: String, _ key: String) throws -> Date {
    if text.count == 16, let date = times.date(from: text) { return date }
    if text.count == 19,
      let date = Self.formatter("yyyy-MM-dd'T'HH:mm:ss", calendar).date(from: text)
    {
      return date
    }
    if let date = ISO8601DateFormatter().date(from: text) { return date }
    throw AssistantError("\(key) must be a local time like 2026-12-24T14:00.")
  }
}
