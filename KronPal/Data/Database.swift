import Foundation

/// The app's data in one SQLite file. The app works with a `Journal` in memory and hands over a new
/// one after each change. Only the fields that differ are written, each with a stamp of when and
/// where it changed, so changes from several devices can be merged.
final class Database {
  let url: URL
  private(set) var format: DateFormat
  private(set) var device = ""
  private let sql: SQLite
  private let now: () -> Date
  /// What the file contains, to find out what changed.
  private var saved = Journal()
  private var positions: [String: [String: Double]] = [:]
  private var clock = StampClock(device: "")

  /// Opens the file or creates it. Data from before there was a database is taken over from
  /// `legacy`, which stays as it is.
  init(
    _ url: URL, legacy: URL? = nil, calendar: Calendar = .current,
    now: @escaping () -> Date = { Date() }
  ) throws {
    self.url = url
    self.now = now
    format = DateFormat(calendar)
    let files = FileManager.default
    try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let legacy, !files.fileExists(atPath: url.path), files.fileExists(atPath: legacy.path) {
      try Self.convert(legacy, to: url, calendar: calendar, now: now)
    }
    sql = try SQLite(url.path)
    let version = try sql.run("PRAGMA user_version").first?["user_version"]?.int ?? 0
    guard version <= Schema.version else {
      throw DataError("It was saved by a newer version of KronPal.")
    }
    try sql.run("PRAGMA journal_mode = WAL")
    if version == 0 {
      try sql.transaction {
        try sql.run(
          """
          CREATE TABLE IF NOT EXISTS calendar_cache (id TEXT PRIMARY KEY NOT NULL, title TEXT, start TEXT,
          minutes INTEGER, all_day INTEGER, event_key TEXT, calendar_id TEXT) STRICT
          """)
        try sql.run("CREATE TABLE IF NOT EXISTS device_setting (id TEXT PRIMARY KEY NOT NULL, value TEXT) STRICT")
        try sql.run(
          """
          CREATE TABLE IF NOT EXISTS pending_change (table_name TEXT NOT NULL, row_id TEXT NOT NULL,
          PRIMARY KEY (table_name, row_id)) STRICT
          """)
      }
    }
    if version > 0, version < Schema.version { try keepCopy(of: version) }
    // Also adds tables and fields that are newer than the file.
    try sql.transaction {
      for table in Schema.tables {
        try sql.run(table.sql)
        let known = Set(
          try sql.run("PRAGMA table_info(\(table.name))").compactMap { $0["name"]?.text })
        for column in table.all where !known.contains(column.name) {
          try sql.run("ALTER TABLE \(table.name) ADD COLUMN \(column.sql)")
        }
      }
      // Apart from `calendar_cache`, whose columns older versions rely on.
      try sql.run(
        "CREATE TABLE IF NOT EXISTS event_detail (id TEXT PRIMARY KEY NOT NULL, value TEXT) STRICT")
      try sql.run("PRAGMA user_version = \(Schema.version)")
    }
    if let known = try deviceSetting("device_id") {
      device = known
    } else {
      device = String(UUID().uuidString.lowercased().suffix(12))
      try setDeviceSetting("device_id", device)
    }
    clock = StampClock(device: device, last: try deviceSetting("last_stamp") ?? "")
    try forgetOldDeletions()
  }
  func close() { sql.close() }
  /// Older versions of the app cannot open the file once it is upgraded, so they get a copy.
  /// Each attempt makes its own, as an upgrade can fail and the file be used for longer after that.
  private func keepCopy(of version: Int) throws {
    let files = FileManager.default
    let folder = url.deletingLastPathComponent().appending(path: "Backups")
    let name = "kronpal version \(version)"
    var copy = folder.appending(path: name + ".sqlite")
    var number = 2
    // SQLite would read files left next to an earlier copy as part of this one.
    while ["", "-wal", "-shm", "-journal"].contains(where: { files.fileExists(atPath: copy.path + $0) }) {
      copy = folder.appending(path: "\(name) (\(number)).sqlite")
      number += 1
    }
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    // Only a complete copy gets the final name.
    let draft = folder.appending(path: UUID().uuidString + ".new")
    defer {
      for end in ["", "-wal", "-shm", "-journal"] { try? files.removeItem(atPath: draft.path + end) }
    }
    try sql.run("VACUUM INTO ?", [.text(draft.path)])
    let check = try SQLite(draft.path)
    defer { check.close() }
    guard try check.run("PRAGMA integrity_check").first?["integrity_check"]?.text == "ok",
      try check.run("PRAGMA user_version").first?["user_version"]?.int == version
    else { throw DataError("The copy of your data from before the update is damaged.") }
    check.close()
    try files.moveItem(at: draft, to: copy)
  }

  /// Builds the database next to its final place and only moves it there once it is proven to
  /// contain everything.
  private static func convert(
    _ legacy: URL, to url: URL, calendar: Calendar, now: @escaping () -> Date
  ) throws {
    let files = FileManager.default
    let draft = url.appendingPathExtension("new")
    func clean() { for end in ["", "-wal", "-shm"] { try? files.removeItem(atPath: draft.path + end) } }
    clean()
    var original = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: legacy))
    try original.checkLegacyIDs(converting: true)
    let journal = original.cleaned(DateFormat(calendar))
    guard journal.projects.count == original.projects.count,
      journal.tasks.count == original.tasks.count, journal.notes.count == original.notes.count,
      journal.log.count == original.log.count, journal.events.count == original.events.count
    else { throw DataError("Your data could not be converted to the new format.") }
    let database = try Database(draft, calendar: calendar, now: now)
    defer {
      database.close()
      clean()
    }
    try database.commit(journal)
    let copy = try database.load()
    guard copy.rows(database.format) == journal.rows(database.format), copy.sync == journal.sync,
      copy.assistant == journal.assistant, copy.dragScrollSpeed == journal.dragScrollSpeed,
      copy.events.count == journal.events.count
    else { throw DataError("Your data could not be converted to the new format.") }
    // Puts everything into the one file that is moved.
    try database.sql.run("PRAGMA journal_mode = DELETE")
    database.close()
    try files.moveItem(at: draft, to: url)
  }

  /// Build a complete replacement before moving the original and its SQLite side files together.
  static func recover(
    _ journal: Journal, at url: URL, calendar: Calendar, now: @escaping () -> Date
  ) throws {
    let files = FileManager.default
    let folder = url.deletingLastPathComponent()
    let draft = folder.appending(path: UUID().uuidString + ".sqlite")
    defer {
      for end in ["", "-wal", "-shm", "-journal"] { try? files.removeItem(atPath: draft.path + end) }
    }
    let replacement = try Database(draft, calendar: calendar, now: now)
    defer { replacement.close() }
    try replacement.commit(journal)
    _ = try replacement.load()
    try replacement.sql.run("PRAGMA journal_mode = DELETE")
    replacement.close()

    let original = folder.appending(path: "KronPal before recovery \(UUID()).sqlite")
    var moved: [(URL, URL)] = []
    do {
      for end in ["-wal", "-shm", "-journal", ""] {
        let source = URL(fileURLWithPath: url.path + end)
        guard files.fileExists(atPath: source.path) else { continue }
        guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
          throw DataError("The original database is not a regular file.")
        }
        let destination = URL(fileURLWithPath: original.path + end)
        try files.moveItem(at: source, to: destination)
        moved.append((source, destination))
      }
      try files.moveItem(at: draft, to: url)
    } catch {
      for (source, destination) in moved.reversed() {
        try files.moveItem(at: destination, to: source)
      }
      throw error
    }
  }

  // MARK: Reading

  private func row(_ table: Table, _ raw: [String: Value]) -> Row {
    var values: [String: Value] = [:]
    for column in table.all { values[column.name] = raw[column.name].flatMap(column.cast) ?? .null }
    return Row(id: raw["id"]?.text ?? "", values: values)
  }
  private func stamps(_ raw: [String: Value]) -> [String: String] {
    let data = Data((raw["stamps"]?.text ?? "").utf8)
    return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
  }
  private func encode(_ stamps: [String: String]) throws -> Value {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return .text(String(decoding: try encoder.encode(stamps), as: UTF8.self))
  }
  private func record(_ table: Table, _ id: String) throws -> Record? {
    guard let raw = try sql.run("SELECT * FROM \(table.name) WHERE id = ?", [.text(id)]).first
    else { return nil }
    return Record(table: table.name, id: id, values: row(table, raw).values, stamps: stamps(raw))
  }

  /// Reads everything again as days of another time zone.
  func load(in calendar: Calendar) throws -> Journal {
    let old = format
    format = DateFormat(calendar)
    do { return try load() } catch {
      format = old
      throw error
    }
  }
  func load() throws -> Journal {
    var rows: Rows = [:]
    var positions: [String: [String: Double]] = [:]
    for table in Schema.tables {
      let order = table.ordered ? "position, id" : "rowid"
      let list = try sql.run(
        "SELECT * FROM \(table.name) WHERE deleted_at IS NULL ORDER BY \(order)"
      ).map { row(table, $0) }
      rows[table.name] = list
      if table.ordered {
        positions[table.name] = Dictionary(
          firstWins: list.map { ($0.id, $0["position"].real ?? 0) })
      }
    }
    var journal = Journal(rows, format)
    func decode<T: Decodable>(_ key: String, _ type: T.Type) throws -> T? {
      try deviceSetting(key).flatMap { try? JSONDecoder().decode(type, from: Data($0.utf8)) }
    }
    journal.dragScrollSpeed = try decode("drag_scroll_speed", Double.self) ?? 1
    journal.sync = try decode("apple_sync", SyncSettings.self) ?? SyncSettings()
    journal.assistant = try decode("assistant", AssistantSettings.self) ?? AssistantSettings()
    journal.left = try decode("left_timers", [UUID: LeftTimer].self) ?? [:]
    journal.countLeft()
    journal.session?.seen = try deviceSetting("timer_seen").flatMap(DateFormat.instant)
    var details: [String: EventDetails] = [:]
    for raw in try sql.run("SELECT * FROM event_detail") {
      guard let id = raw["id"]?.text, let value = raw["value"]?.text else { continue }
      details[id] = try? JSONDecoder().decode(EventDetails.self, from: Data(value.utf8))
    }
    journal.events += try sql.run("SELECT * FROM calendar_cache ORDER BY rowid").compactMap { raw in
      guard let id = raw["id"]?.text.flatMap(UUID.init),
        let start = raw["start"]?.text.flatMap(DateFormat.instant)
      else { return nil }
      return Appointment(
        id: id, title: raw["title"]?.text ?? "", start: start, duration: raw["minutes"]?.int ?? 0,
        allDay: raw["all_day"]?.bool ?? false, externalID: raw["event_key"]?.text,
        calendarID: raw["calendar_id"]?.text,
        details: details[id.uuidString])
    }
    // The timer can arrive before its task, and shows up with it.
    if let id = journal.session?.taskID, try record(Schema.task, id.uuidString) == nil {
      journal.session = nil
    }
    saved = journal
    self.positions = positions
    // None of this is in `saved`, so the next commit does it everywhere.
    journal.keepGroups()
    // A task that was finished, deleted or archived elsewhere cannot keep running.
    journal.endFinishedSession()
    return journal
  }

  // MARK: Saving

  private struct Change {
    let table: Table
    var rows: [(id: String, old: Row?, new: Row?)] = []
    /// IDs in their new order. Groups have one list per project.
    var orders: [[String]] = []
    /// All new rows.
    var all: () -> [Row] = { [] }
  }
  /// Finds what differs without formatting what does not, as this runs on every change.
  private func compare<T: Equatable>(
    _ table: Table, _ old: [T], _ new: [T], id: (T) -> String, row: @escaping (T) -> Row
  ) -> Change {
    var change = Change(table: table)
    guard old != new else { return change }
    let head = zip(old, new).prefix { $0 == $1 }.count
    let tail = zip(old.dropFirst(head).reversed(), new.dropFirst(head).reversed())
      .prefix { $0 == $1 }.count
    let from = Dictionary(firstWins: old[head..<(old.count - tail)].map { (id($0), $0) })
    var left = Set(from.keys)
    for item in new[head..<(new.count - tail)] {
      let key = id(item)
      left.remove(key)
      if from[key] != item { change.rows.append((key, from[key].map(row), row(item))) }
    }
    for key in left.sorted() { change.rows.append((key, row(from[key]!), nil)) }
    if table.ordered {
      change.orders = [new.map(id)]
      change.all = { new.map(row) }
    }
    return change
  }
  private func changes(from old: Journal, to new: Journal) -> [Change] {
    func own(_ events: [Appointment]) -> [Appointment] { events.filter { $0.externalID == nil } }
    func same(_ id: String) -> Row { Row(id: id, values: [:]) }
    var groups = compare(
      Schema.group, old.ownedGroups, new.ownedGroups, id: { $0.group.id.uuidString },
      row: format.row)
    if !groups.orders.isEmpty {
      groups.orders = new.projects.map { $0.groups.map(\.id.uuidString) }
    }
    var result = [
      compare(
        Schema.project, old.projects, new.projects, id: { $0.id.uuidString }, row: format.row),
      groups,
      compare(Schema.task, old.tasks, new.tasks, id: { $0.id.uuidString }, row: format.row),
      compare(Schema.block, old.blocks, new.blocks, id: { $0.id.uuidString }, row: format.row),
      compare(Schema.habit, old.habits, new.habits, id: { $0.id.uuidString }, row: format.row),
      compare(
        Schema.habitEntry, old.habitLog, new.habitLog, id: { $0.id.uuidString }, row: format.row),
      compare(Schema.note, old.notes, new.notes, id: { $0.id.uuidString }, row: format.row),
      compare(Schema.time, old.log, new.log, id: { $0.id.uuidString }, row: format.row),
      compare(
        Schema.timer, old.session.map { [$0] } ?? [], new.session.map { [$0] } ?? [],
        id: { _ in "timer" }, row: format.row),
      compare(Schema.setting, old.settings, new.settings, id: \.id, row: { $0 }),
    ]
    if old.tasks != new.tasks {
      result.append(
        compare(
          Schema.tag, old.ownedTags, new.ownedTags, id: { $0.id.uuidString }, row: format.row))
    }
    if old.events != new.events {
      result.append(
        compare(
          Schema.event, own(old.events), own(new.events), id: { $0.id.uuidString }, row: format.row))
    }
    if old.dismissed != new.dismissed {
      result.append(
        compare(
          Schema.dismissed, old.dismissed.map(format.day).sorted(),
          new.dismissed.map(format.day).sorted(), id: { $0 }, row: same))
    }
    if old.hiddenReminders != new.hiddenReminders {
      result.append(
        compare(
          Schema.hidden, old.hiddenReminders.sorted(), new.hiddenReminders.sorted(), id: { $0 },
          row: same))
    }
    return result
  }

  /// Saves what changed since the last time, all of it or nothing. Tasks in `replaced` continue
  /// under another ID, so their old rows go away without a trace.
  func commit(_ journal: Journal, replaced: Set<UUID> = []) throws {
    // SQLite would keep writing to a deleted file without complaining.
    guard FileManager.default.fileExists(atPath: url.path) else {
      throw DataError("The file with your data is missing.")
    }
    let new = journal
    var old = saved
    old.tasks.removeAll { replaced.contains($0.id) }
    var positions = positions
    var clock = clock
    let date = now()
    try sql.transaction {
      for id in replaced {
        try forget(id.uuidString)
        positions["task"]?[id.uuidString] = nil
      }
      // One stamp for everything done at once, so it can also be restored at once.
      var stamp: String?
      func mark() -> String {
        if let stamp { return stamp }
        let next = clock.next(date)
        stamp = next
        return next
      }
      var used: Set<String> = []
      for change in changes(from: old, to: new) {
        let table = change.table
        var rows = change.rows
        var moved: [String: Double] = [:]
        if !change.orders.isEmpty {
          for (id, _, new) in rows where new == nil { positions[table.name]?[id] = nil }
          for order in change.orders {
            moved.merge(Order.fix(order, positions[table.name] ?? [:])) { $1 }
          }
          positions[table.name, default: [:]].merge(moved) { $1 }
          let listed = Set(rows.map(\.id))
          let others = moved.keys.filter { !listed.contains($0) }.sorted()
          if !others.isEmpty {
            let full = Dictionary(firstWins: change.all().map { ($0.id, $0) })
            // Complete, as a group that `repair` made up is not in the database yet.
            for id in others { rows.append((id, full[id], full[id])) }
          }
        }
        for (id, old, new) in rows {
          if let new {
            used.formUnion(["parent_id", "task_id", "step_id"].compactMap { new[$0].text })
            // Pausing because the user was away is not their choice. It dates from when they left,
            // so it does not override a timer they started on another device since.
            if table.name == "timer", old?["away_since"] == .null,
              let left = new["away_since"].text.flatMap(DateFormat.instant)
            {
              let last = try record(table, id)?.stamp("away_since") ?? ""
              var past = StampClock(device: device, last: last)
              let stamp = past.next(left)
              clock.observe(stamp)
              try write(table, id, old, new, position: nil, stamp: { stamp })
            } else {
              try write(table, id, old, new, position: moved[id], stamp: mark)
            }
          } else if let old, !(try forgetImport(table, old, journal)) {
            try save(table, id, ["deleted_at": .text(DateFormat.instant(date))], stamp: mark())
          }
        }
      }
      // Anything that refers to an imported reminder makes it more than a copy.
      for id in used.sorted() {
        guard let task = try record(Schema.task, id), task.isBase else { continue }
        // Only a field that is the same everywhere is marked. The others may have been edited on
        // another device, which must not lose to values nobody chose here.
        try update(Schema.task, id, [:], ["*": StampClock.base, "reminder_key": mark()])
        try markPending(Schema.task, id)
      }
      if old.events != new.events { try cache(new.events.filter { $0.externalID != nil }) }
      try saveDevice(old, new)
      if clock.last != self.clock.last { try setDeviceSetting("last_stamp", clock.last) }
    }
    saved = new
    self.positions = positions
    self.clock = clock
  }

  /// Reminders are imported by each device itself. As long as the user did nothing with one here, it
  /// is only a copy: it is not synced, and it goes away without a trace.
  private func isCopy(_ row: Row) -> Bool {
    row["reminder_key"] != .null && row["project_id"] == .null && row["parent_id"] == .null
      && row["planned_start"] == .null
      && row["estimate_minutes"] == .int(WorkItem.defaultEstimate) && row["notes"] == .null
      && row["important"] != .bool(true)
  }
  private static let copiedFields: Set = [
    "title", "done", "completed_at", "deadline", "last_touched",
  ]

  private func write(
    _ table: Table, _ id: String, _ old: Row?, _ new: Row, position: Double?,
    stamp: () -> String
  ) throws {
    let existing = try record(table, id)
    var fields = new.values
    if let existing {
      // Overlaps are only taken out in memory, but an edited entry is saved as the user saw it.
      let isEditedTime = table.growing != nil && new["edited"].bool == true
      let before = isEditedTime ? existing.values : old?.values ?? existing.values
      fields = fields.filter { before[$0.key] != $0.value }
      if existing.values["deleted_at"] != .null { fields["deleted_at"] = .null }
      // They only make sense together, so the same device has to win for both.
      if table.name == "task", fields["done"] != nil || fields["completed_at"] != nil {
        for name in ["done", "completed_at"] { fields[name] = new[name] }
      }
    }
    if let position { fields["position"] = .real(position) }
    // Corrected time changes the countdown everywhere. Saving that as a change of the timer would
    // override it being paused or started elsewhere.
    if table.name == Schema.timer.name, new["countdown_id"] != .null,
      Set(fields.keys) == ["elapsed_seconds"]
    {
      return
    }
    guard existing == nil || !fields.isEmpty else { return }
    let local = Set(table.columns.filter(\.local).map(\.name))
    let shared = Set(fields.keys).subtracting(local)
    if let existing {
      let copied =
        table.name == "task" && existing.isBase && shared.isSubset(of: Self.copiedFields)
      if shared.isEmpty || copied {
        try update(table, id, fields, existing.stamps)
      } else {
        try save(table, id, fields, stamp: stamp())
      }
    } else {
      let copied =
        table.name == "task" && isCopy(new)
        && id == new["reminder_key"].text.map { WorkItem.id(reminder: $0).uuidString }
      var stamps = ["*": copied ? StampClock.base : stamp()]
      // Another device may have deleted this time already, which wins over logging it.
      if table.growing != nil, new["edited"].bool != true { stamps["deleted_at"] = StampClock.base }
      if table.name == "task", fields["notes"]?.text != nil {
        TextEdits.note(stamp(), by: device, in: &stamps)
      }
      try insert(table, id, fields, stamps)
      if !copied { try markPending(table, id) }
    }
  }
  /// Writes fields the user changed.
  private func save(
    _ table: Table, _ id: String, _ fields: [String: Value], stamp: String
  ) throws {
    guard let existing = try record(table, id) else { return }
    var stamps = existing.stamps
    if table.whole {
      let deleted = existing.stamp("deleted_at")
      stamps = ["*": stamp]
      // Changing time is no decision to bring it back if it was deleted elsewhere.
      if table.growing != nil, fields["deleted_at"] == nil { stamps["deleted_at"] = deleted }
    } else {
      let local = Set(table.columns.filter(\.local).map(\.name))
      for name in fields.keys where !local.contains(name) { stamps[name] = stamp }
      if table.name == "task", fields["notes"] != nil {
        TextEdits.note(stamp, by: device, in: &stamps)
      }
    }
    try update(table, id, fields, stamps)
    try markPending(table, id)
  }
  private func insert(
    _ table: Table, _ id: String, _ fields: [String: Value], _ stamps: [String: String]
  ) throws {
    let columns = table.all.map(\.name).filter { fields[$0] != nil }
    try sql.run(
      "INSERT INTO \(table.name) (\((["id"] + columns + ["stamps"]).joined(separator: ", "))) "
        + "VALUES (\(Array(repeating: "?", count: columns.count + 2).joined(separator: ", ")))",
      [.text(id)] + columns.map { fields[$0]! } + [encode(stamps)])
  }
  private func update(
    _ table: Table, _ id: String, _ fields: [String: Value], _ stamps: [String: String]
  ) throws {
    let columns = table.all.map(\.name).filter { fields[$0] != nil }
    try sql.run(
      "UPDATE \(table.name) SET \((columns + ["stamps"]).map { $0 + " = ?" }.joined(separator: ", "))"
        + " WHERE id = ?",
      columns.map { fields[$0]! } + [encode(stamps), .text(id)])
  }
  private func markPending(_ table: Table, _ id: String) throws {
    try sql.run(
      "INSERT OR IGNORE INTO pending_change (table_name, row_id) VALUES (?, ?)",
      [.text(table.name), .text(id)])
  }
  /// Removes an unused copy of a reminder that is gone from Apple Reminders or not wanted here.
  /// False if the deletion has to be remembered, because the user did it or other devices know the
  /// task. Turning off its list only concerns this device, though.
  private func forgetImport(_ table: Table, _ row: Row, _ new: Journal) throws -> Bool {
    guard table.name == "task", isCopy(row), let key = row["reminder_key"].text,
      !new.hiddenReminders.contains(key)
    else { return false }
    let isWanted = new.sync.includes(.reminders, row["reminder_list_id"].text)
    guard try !isWanted || record(table, row.id)?.isBase == true else { return false }
    try forget(row.id)
    return true
  }
  private func forget(_ task: String) throws {
    try sql.run(
      "DELETE FROM pending_change WHERE table_name = 'task_tag' AND row_id IN "
        + "(SELECT id FROM task_tag WHERE task_id = ?)", [.text(task)])
    try sql.run("DELETE FROM task_tag WHERE task_id = ?", [.text(task)])
    try sql.run("DELETE FROM task WHERE id = ?", [.text(task)])
    try sql.run(
      "DELETE FROM pending_change WHERE table_name = 'task' AND row_id = ?", [.text(task)])
  }

  private func cache(_ events: [Appointment]) throws {
    try sql.run("DELETE FROM calendar_cache")
    try sql.run("DELETE FROM event_detail")
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    for e in events {
      if let details = e.details, details != EventDetails() {
        try sql.run(
          "INSERT OR IGNORE INTO event_detail VALUES (?, ?)",
          [
            .text(e.id.uuidString),
            .text(String(decoding: try encoder.encode(details), as: UTF8.self)),
          ])
      }
      try sql.run(
        "INSERT OR IGNORE INTO calendar_cache VALUES (?, ?, ?, ?, ?, ?, ?)",
        [
          .text(e.id.uuidString), .text(e.title), .text(DateFormat.instant(e.start)),
          .int(e.duration), .bool(e.allDay), e.externalID.map(Value.text) ?? .null,
          e.calendarID.map(Value.text) ?? .null,
        ])
    }
  }

  // MARK: Settings of this device

  func deviceSetting(_ key: String) throws -> String? {
    try sql.run("SELECT value FROM device_setting WHERE id = ?", [.text(key)]).first?["value"]?.text
  }
  func setDeviceSetting(_ key: String, _ value: String?) throws {
    try sql.run(
      "INSERT OR REPLACE INTO device_setting VALUES (?, ?)",
      [.text(key), value.map(Value.text) ?? .null])
  }
  private func saveDevice(_ old: Journal, _ new: Journal) throws {
    func put<T: Encodable>(_ key: String, _ value: T) throws {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
      try setDeviceSetting(key, String(decoding: encoder.encode(value), as: UTF8.self))
    }
    if old.dragScrollSpeed != new.dragScrollSpeed {
      try put("drag_scroll_speed", new.dragScrollSpeed)
    }
    if old.sync != new.sync { try put("apple_sync", new.sync) }
    if old.assistant != new.assistant { try put("assistant", new.assistant) }
    if old.left != new.left { try put("left_timers", new.left) }
    if old.session?.seen != new.session?.seen {
      try setDeviceSetting("timer_seen", new.session?.seen.map(DateFormat.instant))
    }
  }

  // MARK: Sync

  /// Rows other devices need: only those not sent yet, or all of them for a new device.
  func outgoing(all: Bool = false) throws -> [Record] {
    try Schema.tables.flatMap { table in
      let shared = Set(table.shared.map(\.name))
      return try sql.run(
        "SELECT * FROM \(table.name)"
          + (all
            ? "" : " WHERE id IN (SELECT row_id FROM pending_change WHERE table_name = '\(table.name)')")
      ).compactMap { raw in
        let row = row(table, raw)
        let record = Record(
          table: table.name, id: row.id, values: row.values.filter { shared.contains($0.key) },
          stamps: stamps(raw))
        return record.isBase ? nil : record
      }
    }
  }
  /// Call after the records arrived. Rows changed since then stay on the list.
  func markSent(_ records: [Record]) throws {
    try sql.transaction {
      for sent in records {
        guard let table = Schema.named[sent.table],
          try record(table, sent.id)?.stamps == sent.stamps
        else { continue }
        try sql.run(
          "DELETE FROM pending_change WHERE table_name = ? AND row_id = ?",
          [.text(sent.table), .text(sent.id)])
      }
    }
  }
  /// Takes over changes from other devices. For each field the latest change wins, so the order in
  /// which records arrive does not matter, and neither does receiving one twice. Only notes written
  /// on two devices at the same time are both kept.
  /// Returns true if the timer changed.
  @discardableResult func merge(_ records: [Record]) throws -> Bool {
    var clock = clock
    var timerChanged = false
    try sql.transaction {
      for remote in records {
        guard let table = Schema.named[remote.table] else { continue }
        remote.stamps.values.forEach { clock.observe($0) }
        let local = try record(table, remote.id)
        var values: [String: Value] = [:]
        var stamps: [String: String] = [:]
        var isNewer = false
        let isMineEdited = local?.values["edited"]?.bool == true
        let isTheirsEdited = remote.values["edited"]?.bool == true
        let (seen, theirSeen) = (TextEdits(local?.stamps ?? [:]), TextEdits(remote.stamps))
        let edits = seen.joined(theirSeen)
        for column in table.shared {
          let mine = local?.stamp(column.name) ?? ""
          if let local { stamps[column.name] = local.stamp(column.name) }
          // A field this version or the other one does not know stays as it is.
          guard let value = remote.values[column.name].flatMap(column.cast) else { continue }
          let theirs = remote.stamp(column.name)
          let kept = local?.values[column.name] ?? .null
          // What the user corrected wins over what a device logged by itself.
          if table.growing != nil, local != nil, isMineEdited != isTheirsEdited,
            column.name != "deleted_at"
          {
            if isTheirsEdited {
              values[column.name] = value
              stamps[column.name] = theirs
            } else if value != kept {
              isNewer = true
            }
            continue
          }
          // Two devices can see different parts of the same stretch of work. The longer one counts.
          if column.name == table.growing, local != nil, value != kept, !isMineEdited {
            if (value.real ?? 0) > (kept.real ?? 0) {
              values[column.name] = value
            } else {
              isNewer = true
            }
            stamps[column.name] = max(mine, theirs)
            continue
          }
          if table.name == "task", column.name == "notes", local != nil {
            let (ahead, behind) = (seen.isAhead(of: theirSeen), theirSeen.isAhead(of: seen))
            let result =
              if ahead && behind {
                Value.text(TextEdits.join((kept.text ?? "", mine), (value.text ?? "", theirs)))
              } else if ahead != behind {
                ahead ? kept : value
              } else {
                value.rank > kept.rank ? value : kept
              }
            if result != kept { values[column.name] = result }
            if result != value { isNewer = true }
            stamps[column.name] = max(mine, theirs)
            continue
          }
          if local == nil || theirs > mine || (theirs == mine && value.rank > kept.rank) {
            values[column.name] = value
            stamps[column.name] = theirs
          } else if theirs < mine || value.rank < kept.rank {
            isNewer = true
          }
        }
        stamps.merge(edits) { $1 }
        if local == nil {
          try insert(table, remote.id, values, stamps)
        } else if !values.isEmpty || edits != seen.last {
          try update(table, remote.id, values, stamps)
        }
        if table.name == "timer", !values.isEmpty { timerChanged = true }
        if isNewer { try markPending(table, remote.id) }
      }
      // A device that was offline for months still has the text that was erased here.
      try forgetOldDeletions()
      try setDeviceSetting("last_stamp", clock.last)
    }
    self.clock = clock
    return timerChanged
  }
  /// Logged time that was last deleted by one of these changes from another device.
  func deletedTime(_ records: [Record]) throws -> Set<UUID> {
    var result: Set<UUID> = []
    for remote in records where remote.table == Schema.time.name {
      let stamp = remote.stamp("deleted_at")
      guard remote.values["deleted_at"].map({ $0 != .null }) == true, !stamp.hasSuffix(device),
        try record(Schema.time, remote.id)?.stamp("deleted_at") == stamp
      else { continue }
      if let id = UUID(uuidString: remote.id) { result.insert(id) }
    }
    return result
  }
  func isDeleted(_ entry: Entry) -> Bool {
    (try? record(Schema.time, entry.id.uuidString))
      .map { $0.values["deleted_at"].map { $0 != .null } ?? false } ?? false
  }
  /// When the timer was last changed, on any device.
  func timerChange() throws -> Date? {
    try record(Schema.timer, "timer").flatMap { StampClock.date($0.stamp("task_id")) }
  }
  /// When a task was finished or deleted, if it is.
  func taskEnd(_ id: UUID) throws -> Date? {
    guard let task = try record(Schema.task, id.uuidString) else { return nil }
    let field = task.values["deleted_at"] != .null ? "deleted_at" : "done"
    return field == "done" && task.values["done"] != .bool(true)
      ? nil : StampClock.date(task.stamp(field))
  }

  // MARK: Deleted items

  /// Things that were deleted together.
  struct Deletion: Identifiable, Equatable {
    /// The stamp of the deletion.
    let id: String
    let title: String
    let count: Int
    let date: Date
  }
  static let keepsDeletedFor: Double = 30 * 86400
  private static let restorable = [
    Schema.project, Schema.group, Schema.task, Schema.tag, Schema.block, Schema.habit, Schema.habitEntry,
    Schema.note, Schema.time,
  ]

  func deletions() throws -> [Deletion] {
    var found: [String: (titles: [String], count: Int, date: Date)] = [:]
    for (table, name) in [(Schema.project, "name"), (Schema.task, "title"), (Schema.note, "text")] {
      let order = table.name == "task" ? "parent_id IS NOT NULL, position" : "position"
      for raw in try sql.run(
        "SELECT * FROM \(table.name) WHERE deleted_at IS NOT NULL ORDER BY \(order)")
      {
        let row = row(table, raw)
        guard let date = row["deleted_at"].text.flatMap(DateFormat.instant),
          now().timeIntervalSince(date) < Self.keepsDeletedFor
        else { continue }
        let stamp = Record(table: table.name, id: row.id, values: [:], stamps: stamps(raw))
          .stamp("deleted_at")
        found[stamp, default: ([], 0, date)].titles.append(row[name].text ?? "")
        found[stamp]!.count += 1
      }
    }
    return found.map {
      Deletion(id: $0, title: $1.titles[0], count: $1.count, date: $1.date)
    }.sorted { $0.id > $1.id }
  }
  /// Brings back everything that was deleted together, on all devices.
  func restore(_ deletion: Deletion) throws {
    var clock = clock
    try sql.transaction {
      let stamp = clock.next(now())
      for table in Self.restorable {
        for raw in try sql.run("SELECT * FROM \(table.name) WHERE deleted_at IS NOT NULL") {
          let row = row(table, raw)
          let record = Record(table: table.name, id: row.id, values: [:], stamps: stamps(raw))
          guard record.stamp("deleted_at") == deletion.id else { continue }
          try save(table, row.id, ["deleted_at": .null], stamp: stamp)
          if let key = row["reminder_key"].text {
            try save(
              Schema.hidden, key, ["deleted_at": .text(DateFormat.instant(now()))], stamp: stamp)
          }
        }
      }
      try setDeviceSetting("last_stamp", stamp)
    }
    self.clock = clock
  }
  func eraseOldDeletions() throws { try sql.transaction { try forgetOldDeletions() } }
  /// Erases the text of what was deleted long ago. The empty rows stay, so that a device that was
  /// offline for months cannot bring them back.
  private func forgetOldDeletions() throws {
    let limit = DateFormat.instant(now().addingTimeInterval(-Self.keepsDeletedFor))
    for (table, name) in [
      ("project", "name"), ("task_group", "name"), ("task", "title"), ("task", "notes"),
      ("task_tag", "name"), ("note", "text"),
    ] {
      try sql.run(
        "UPDATE \(table) SET \(name) = '' WHERE deleted_at < ? AND \(name) != ''", [.text(limit)])
    }
    // Added on another device that did not know yet that the task was deleted.
    try sql.run(
      "UPDATE task_tag SET name = '' WHERE name != '' AND task_id IN "
        + "(SELECT id FROM task WHERE deleted_at < ?)", [.text(limit)])
  }
}

/// Positions are plain numbers with room in between, so moving one item changes only that item.
enum Order {
  /// New positions for the items that need one to sort in this order.
  static func fix(_ ids: [String], _ current: [String: Double]) -> [String: Double] {
    var seen = Set<String>()
    let ids = ids.filter { seen.insert($0).inserted }
    let known = ids.map { current[$0] }
    let kept = longestRun(ids, known)
    var result: [String: Double] = [:]
    var last: Double?
    var i = 0
    while i < ids.count {
      if kept[i] {
        last = known[i]
        i += 1
        continue
      }
      // Items i..<end are placed between two that stay. Without room, the next one moves too.
      var end = i
      var step = 1.0
      var start = (last ?? 0) + 1
      while end < ids.count {
        if kept[end], let high = known[end] {
          let count = Double(end - i)
          guard let low = last else {
            start = high - count
            break
          }
          step = (high - low) / (count + 1)
          start = low + step
          if step > max(high.magnitude, low.magnitude).ulp * 4 { break }
          step = 1
          start = low + 1
        }
        end += 1
      }
      for n in i..<end {
        let position = start + Double(n - i) * step
        result[ids[n]] = position
        last = position
      }
      i = end
    }
    return result
  }
  /// The most items that are already in order and can stay where they are.
  private static func longestRun(_ ids: [String], _ known: [Double?]) -> [Bool] {
    func before(_ a: Int, _ b: Int) -> Bool { (known[a]!, ids[a]) < (known[b]!, ids[b]) }
    var ends: [Int] = []
    var previous = [Int?](repeating: nil, count: ids.count)
    for i in ids.indices where known[i] != nil {
      var (low, high) = (0, ends.count)
      while low < high {
        let middle = (low + high) / 2
        if before(ends[middle], i) { low = middle + 1 } else { high = middle }
      }
      previous[i] = low > 0 ? ends[low - 1] : nil
      if low == ends.count { ends.append(i) } else { ends[low] = i }
    }
    var kept = [Bool](repeating: false, count: ids.count)
    var next = ends.last
    while let i = next {
      kept[i] = true
      next = previous[i]
    }
    return kept
  }
}
