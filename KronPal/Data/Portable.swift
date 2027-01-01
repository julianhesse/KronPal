import Foundation

/// `kronpal.json`: everything the user has in KronPal, in one documented file. It has the same
/// tables and fields as the database.
nonisolated enum Portable {
  static let version = 2

  static func encode(_ journal: Journal, _ format: DateFormat) throws -> Data {
    let rows = journal.rows(format)
    var file: [String: Any] = ["format": "kronpal", "version": version]
    // The running timer is left out: it would continue from the time of the export.
    for table in Schema.tables where table.name != "timer" {
      file[table.name] = (rows[table.name] ?? []).map { row in
        var object: [String: Any] = ["id": row.id]
        for column in table.columns where !column.local {
          switch row[column.name] {
          case .null: continue
          case .bool(let v): object[column.name] = v
          case .int(let v): object[column.name] = v
          case .real(let v): object[column.name] = v
          case .text(let v): object[column.name] = v
          }
        }
        return object
      }
    }
    return try JSONSerialization.data(
      withJSONObject: file, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
  }

  /// Reads an exported file, or the `journal.json` of older versions. Says what is wrong instead of
  /// importing only a part.
  static func decode(_ data: Data, _ format: DateFormat) throws -> Journal {
    guard let file = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw DataError("This is not a KronPal file.")
    }
    guard file["format"] as? String == "kronpal" else {
      guard var journal = try? JSONDecoder().decode(Journal.self, from: data) else {
        throw DataError("This is not a KronPal file.")
      }
      try journal.checkLegacyIDs()
      for tag in journal.tasks.flatMap(\.tags) where tag.count > Tag.longest {
        throw DataError("The tag “\(tag)” is longer than \(Tag.longest) characters.")
      }
      journal.session = nil
      journal.repair()
      return journal
    }
    guard let number = file["version"] as? Int else { throw DataError("The version is missing.") }
    guard number <= version else {
      throw DataError("This file was made by a newer version of KronPal.")
    }
    var rows: Rows = [:]
    for table in Schema.tables where table.name != "timer" {
      guard let content = file[table.name] else { continue }
      guard let list = content as? [[String: Any]] else {
        throw DataError("“\(table.name)” has to be a list.")
      }
      var ids = Set<String>()
      rows[table.name] = try list.enumerated().map { i, object in
        let row = try row(table, object, "\(table.name) \(i + 1)", format)
        guard ids.insert(row.id).inserted else {
          throw DataError("\(table.name) \(i + 1): the ID \(row.id) is used twice.")
        }
        return row
      }
    }
    let projects = Set((rows["project"] ?? []).map(\.id))
    // `Journal` drops what refers to nothing. Logged time is not checked, as it outlives its task.
    let tasks = Set((rows["task"] ?? []).map(\.id))
    func check(_ table: String, _ field: String, _ ids: Set<String>, _ kind: String) throws {
      for (i, row) in (rows[table] ?? []).enumerated() {
        guard let id = row[field].text.flatMap(UUID.init), ids.contains(id.uuidString)
        else { throw DataError("\(table) \(i + 1): its \(kind) is not in the file.") }
      }
    }
    try check("task_group", "project_id", projects, "project")
    try check("time_block", "project_id", projects, "project")
    try check("task_tag", "task_id", tasks, "task")
    try check("habit", "task_id", tasks, "task")
    try check("habit_entry", "task_id", tasks, "task")
    var repeating = Set<UUID>()
    for (i, row) in (rows["habit"] ?? []).enumerated() {
      guard let id = row["task_id"].text.flatMap(UUID.init), repeating.insert(id).inserted
      else { throw DataError("habit \(i + 1): its task has two habits.") }
    }
    var journal = Journal(rows, format)
    journal.keepGroups()
    return journal
  }

  private static let required = [
    "project": ["name"], "task_group": ["name", "project_id"], "task": ["title"], "note": ["text"],
    "task_tag": ["task_id", "name"],
    "event": ["title", "start", "minutes"],
    "time_block": ["project_id", "start", "minutes"], "time_entry": ["task_id", "day", "seconds"],
    "habit": ["task_id", "since"], "habit_entry": ["task_id", "day"],
  ]
  private static func row(
    _ table: Table, _ object: [String: Any], _ place: String, _ format: DateFormat
  ) throws -> Row {
    func fail(_ field: String, _ problem: String) -> DataError {
      DataError("\(place): “\(field)” \(problem).")
    }
    var row = Row(id: "", values: [:])
    if [Schema.setting, Schema.dismissed, Schema.hidden].contains(where: { $0.name == table.name }) {
      guard let id = object["id"] as? String else { throw fail("id", "is missing") }
      guard table.name != "dismissed_day" || format.local(id) != nil else {
        throw fail("id", "has to be a day such as 2026-12-25")
      }
      row.id = id
    } else if let text = object["id"] {
      guard let id = (text as? String).flatMap(UUID.init) else { throw fail("id", "is not a UUID") }
      row.id = id.uuidString
    } else {
      row.id = UUID().uuidString
    }
    for column in table.columns where !column.local {
      guard let any = object[column.name], !(any is NSNull) else {
        if required[table.name]?.contains(column.name) == true {
          throw fail(column.name, "is missing")
        }
        continue
      }
      guard let value = value(any).flatMap(column.cast) else {
        throw fail(column.name, "has the wrong type")
      }
      if let text = value.text {
        let isValid =
          switch column.name {
          case "planned_start", "start", "started_at", "last_touched", "completed_at",
            "archived_at":
            DateFormat.instant(text) != nil
          case "since": Day(text) != nil
          case "day" where table.name == "habit_entry": Day(text) != nil
          case "deadline", "day": format.local(text) != nil
          case "name" where table.name == "task_tag":
            (Tag.clean(text)?.count).map { $0 <= Tag.longest } == true
          case "unit": Rhythm.Unit(rawValue: text) != nil
          case "weekdays": Rhythm.days(text) != nil
          case "project_id", "group_id", "parent_id", "task_id": UUID(uuidString: text) != nil
          default: true
          }
        guard isValid else { throw fail(column.name, "cannot be “\(text)”") }
      }
      if let number = value.real {
        // Keeps date arithmetic safe. A hundred years are enough for any task.
        let limit = column.kind == .real ? 3e9 : 5e7
        guard number >= 0, number <= limit else { throw fail(column.name, "is out of range") }
      }
      row.values[column.name] = value
    }
    if table.name == "habit" {
      guard row["every"].int != 0 else { throw fail("every", "is out of range") }
      guard Rhythm(row) != nil else {
        throw DataError("\(place): it needs “every” with “unit”, or “weekdays”.")
      }
    }
    if table.name == "task", row["last_touched"] == .null {
      row.values["last_touched"] = .text(DateFormat.instant(Date()))
    }
    return row
  }
  private static func value(_ any: Any) -> Value? {
    if let text = any as? String { return .text(text) }
    guard let number = any as? NSNumber else { return nil }
    if CFGetTypeID(number) == CFBooleanGetTypeID() { return .bool(number.boolValue) }
    return Int(exactly: number.doubleValue).map(Value.int) ?? .real(number.doubleValue)
  }
}

nonisolated extension Journal {
  /// Imports can be corrected by hand. At launch keep every record and let the first keep its ID.
  mutating func checkLegacyIDs(converting: Bool = false) throws {
    func unique<T>(_ items: inout [T], _ key: WritableKeyPath<T, UUID>, _ kind: String) throws {
      var seen = Set<UUID>()
      for i in items.indices where !seen.insert(items[i][keyPath: key]).inserted {
        guard converting else { throw DataError("The \(kind) ID \(items[i][keyPath: key]) is used twice.") }
        items[i][keyPath: key] = UUID()
      }
    }
    try unique(&projects, \.id, "project")
    try unique(&tasks, \.id, "task")
    try unique(&notes, \.id, "note")
    try unique(&events, \.id, "event")
    try unique(&blocks, \.id, "time block")
    try unique(&log, \.id, "time entry")

    // Groups share one table, even when they belong to different projects.
    var groups = Set<UUID>()
    for p in projects.indices {
      var local = Set<UUID>()
      for g in projects[p].groups.indices {
        let id = projects[p].groups[g].id
        let firstHere = local.insert(id).inserted
        guard !groups.insert(id).inserted else { continue }
        guard converting else { throw DataError("The group ID \(id) is used twice.") }
        let replacement = UUID()
        projects[p].groups[g].id = replacement
        guard firstHere else { continue }
        let project = projects[p].id
        for i in tasks.indices where tasks[i].projectID == project && tasks[i].groupID == id {
          tasks[i].groupID = replacement
        }
        for i in blocks.indices where blocks[i].projectID == project && blocks[i].groupID == id {
          blocks[i].groupID = replacement
        }
      }
    }
  }
}

/// The files of the open folder, for people and other apps.
nonisolated struct OpenFiles {
  let journal: Journal
  let calendar: Calendar
  private var format: DateFormat { DateFormat(calendar) }

  /// Content by path inside the folder.
  func all() throws -> [String: Data] {
    var files = ["kronpal.json": try Portable.encode(journal, format)]
    for (name, text) in projects() { files["projects/" + name] = Data(text.utf8) }
    files["inbox.md"] = Data(outline(nil).utf8)
    files["time.csv"] = Data(time().utf8)
    files["plan.ics"] = Data(plan().utf8)
    if let guide = Bundle.main.url(forResource: "Format", withExtension: "md") {
      files["README.md"] = try Data(contentsOf: guide)
    }
    return files
  }

  /// In the header of each outline, to tell our files from the user's own.
  static let marker = "kronpal_id: "

  private func projects() -> [(String, String)] {
    var used = Set<String>()
    return journal.projects.map { project in
      let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        .union(.newlines)
      var name = project.name.components(separatedBy: forbidden).joined(separator: "-")
        .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
      while name.utf8.count > 200 { name.removeLast() }
      if name.isEmpty { name = "Project" }
      var unique = name
      var n = 2
      // Most Mac disks do not tell upper from lower case.
      while !used.insert(unique.lowercased()).inserted {
        unique = "\(name) \(n)"
        n += 1
      }
      return (unique + ".md", outline(project))
    }
  }
  private func line(_ text: String) -> String {
    text.components(separatedBy: .newlines).joined(separator: " ")
  }
  private func outline(_ project: Project?) -> String {
    var text = ""
    if let project {
      text += "---\n\(Self.marker)\(project.id.uuidString)\n"
      if let deadline = project.deadline { text += "deadline: \(format.deadline(deadline))\n" }
      if let archived = project.archived { text += "archived: \(format.day(archived))\n" }
      text += "---\n\n"
    }
    text += "# \(line(project?.name ?? "Inbox"))\n"
    let children = Dictionary(grouping: journal.tasks, by: \.parentID)
    func add(_ tasks: [WorkItem], _ depth: Int) {
      for task in tasks {
        text += String(repeating: "  ", count: depth) + "- [\(task.done ? "x" : " ")] "
        text += line(task.title) + " (" + details(task) + ")\n"
        if !task.notes.isEmpty {
          let start = String(repeating: "  ", count: depth + 1) + "> "
          text += task.notes.components(separatedBy: .newlines).map { start + $0 + "\n" }.joined()
        }
        add(children[task.id] ?? [], depth + 1)
      }
    }
    let top = (children[nil] ?? []).filter { $0.projectID == project?.id }
    if let project {
      for group in project.groups {
        text += "\n## \(line(group.name))\(group.archived == nil ? "" : " (archived)")\n\n"
        add(top.filter { $0.groupID == group.id }, 0)
      }
    } else if !top.isEmpty {
      text += "\n"
      add(top, 0)
    }
    let notes = journal.notes.filter { $0.projectID == project?.id }
    if !notes.isEmpty {
      text += "\n## Notes\n\n"
      for note in notes {
        text += "- " + note.text.components(separatedBy: .newlines).joined(separator: "\n  ") + "\n"
      }
    }
    return text
  }
  private func details(_ task: WorkItem) -> String {
    var parts = ["\(task.minutes) min"]
    if task.important { parts.append("important") }
    if let start = task.start {
      let c = calendar.dateComponents([.hour, .minute], from: start)
      parts.append(
        "planned \(format.day(start)) " + String(format: "%02d:%02d", c.hour!, c.minute!))
    }
    if let deadline = task.deadline {
      parts.append("due " + format.deadline(deadline).replacingOccurrences(of: "T", with: " "))
    }
    if let date = task.completed { parts.append("done " + format.day(date)) }
    if !task.tags.isEmpty { parts.append("tags: " + task.tags.joined(separator: ", ")) }
    if let habit = journal.habits.first(where: { $0.taskID == task.id }) {
      let text = habit.rhythm.text
      parts.append("repeats " + text.prefix(1).lowercased() + text.dropFirst())
      let days = journal.habitLog.filter { $0.taskID == task.id }.map(\.day)
      if let last = days.max() { parts.append("last done " + last.text) }
    }
    return parts.joined(separator: ", ")
  }

  private func time() -> String {
    func quoted(_ text: String) -> String {
      "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
    let tasks = Dictionary(firstWins: journal.tasks.map { ($0.id, $0) })
    let projects = Dictionary(firstWins: journal.projects.map { ($0.id, $0.name) })
    let rows = journal.log.map { entry in
      let task = tasks[entry.taskID]
      return [
        format.day(entry.day), entry.start.map { DateFormat.instant($0) } ?? "",
        entry.start.map { DateFormat.instant($0.addingTimeInterval(entry.seconds)) } ?? "",
        String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), entry.seconds / 60),
        quoted(task?.projectID.flatMap { projects[$0] } ?? ""), quoted(task?.title ?? ""),
        entry.taskID.uuidString,
      ].joined(separator: ",")
    }
    return (["day,start,end,minutes,project,task,task_id"] + rows).joined(separator: "\r\n")
      + "\r\n"
  }

  private func plan() -> String {
    func stamp(_ date: Date) -> String {
      let text = DateFormat.instant(date)
      return text.prefix(19).filter { $0 != "-" && $0 != ":" } + "Z"
    }
    func escaped(_ text: String) -> String {
      line(text).replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: ";", with: "\\;").replacingOccurrences(of: ",", with: "\\,")
    }
    func description(_ text: String) -> String {
      text.components(separatedBy: .newlines).map(escaped).joined(separator: "\\n")
    }
    // Lines may have 75 bytes. Longer ones continue after a line break and a space.
    func folded(_ text: String) -> String {
      var result = ""
      var length = 0
      for c in text.unicodeScalars {
        let size = String(c).utf8.count
        if length + size > 74 {
          result += "\r\n "
          length = 1
        }
        result.unicodeScalars.append(c)
        length += size
      }
      return result
    }
    var lines = [
      "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//KronPal//KronPal//EN", "CALSCALE:GREGORIAN",
      "X-WR-CALNAME:KronPal",
    ]
    let archive = journal.archive
    for task in journal.tasks {
      guard let start = task.start, !archive.hides(task) else { continue }
      lines += [
        "BEGIN:VEVENT", "UID:\(task.id.uuidString)@kronpal", "DTSTAMP:" + stamp(task.touched),
        "DTSTART:" + stamp(start),
        "DTEND:" + stamp(start.adding(minutes: task.minutes)),
        folded("SUMMARY:" + (task.done ? "✓ " : "") + escaped(task.title)),
      ]
      if !task.notes.isEmpty { lines.append(folded("DESCRIPTION:" + description(task.notes))) }
      lines.append("END:VEVENT")
    }
    for block in journal.blocks where !archive.contains(block) {
      lines += [
        "BEGIN:VEVENT", "UID:\(block.id.uuidString)@kronpal", "DTSTAMP:" + stamp(block.start),
        "DTSTART:" + stamp(block.start), "DTEND:" + stamp(block.end),
        folded("SUMMARY:" + escaped(journal.name(of: block))), "END:VEVENT",
      ]
    }
    return (lines + ["END:VCALENDAR"]).joined(separator: "\r\n") + "\r\n"
  }
}
