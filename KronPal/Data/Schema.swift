import CryptoKit
import Foundation

nonisolated struct Column {
  enum Kind { case text, int, real, bool }
  let name: String
  let kind: Kind
  /// Only means something on this device, so it is neither synced nor exported.
  var local = false

  var sql: String {
    let type =
      switch kind {
      case .text: "TEXT"
      case .int, .bool: "INTEGER"
      case .real: "REAL"
      }
    return "\(name) \(type)"
  }
  /// Nil when the value has the wrong type.
  func cast(_ value: Value) -> Value? {
    if value == .null { return .null }
    return switch kind {
    case .text: value.text.map(Value.text)
    case .int: value.int.map(Value.int)
    case .real: value.real.map(Value.real)
    case .bool: value.bool.map(Value.bool)
    }
  }
}
/// A table whose rows sync between devices. Its fields are described in Format.md, which users get
/// with every export, so a change here needs one there.
nonisolated struct Table {
  let name: String
  let columns: [Column]
  /// The user decides the order, kept in a `position` column.
  var ordered = false
  /// Fields only make sense together, so the newest version of the row wins as a whole.
  var whole = false
  /// Never gets smaller when merging, whatever is newer. Only rows marked as `edited` can, and they
  /// win over all that are not.
  var growing: String?

  /// Everything two devices exchange.
  var shared: [Column] {
    columns.filter { !$0.local } + (ordered ? [Column(name: "position", kind: .real)] : [])
      + [Column(name: "deleted_at", kind: .text)]
  }
  var all: [Column] { shared + columns.filter(\.local) }
  var sql: String {
    "CREATE TABLE IF NOT EXISTS \(name) (id TEXT PRIMARY KEY NOT NULL, "
      + all.map(\.sql).joined(separator: ", ") + ", stamps TEXT NOT NULL) STRICT"
  }
}
nonisolated enum Schema {
  /// Goes up when an older version of the app would lose something in the file.
  static let version = 2
  static let project = Table(
    name: "project",
    columns: [
      Column(name: "name", kind: .text), Column(name: "color", kind: .text),
      Column(name: "deadline", kind: .text), Column(name: "archived_at", kind: .text),
    ], ordered: true)
  static let group = Table(
    name: "task_group",
    columns: [
      Column(name: "project_id", kind: .text), Column(name: "name", kind: .text),
      Column(name: "archived_at", kind: .text),
    ],
    ordered: true)
  static let task = Table(
    name: "task",
    columns: [
      Column(name: "title", kind: .text), Column(name: "project_id", kind: .text),
      Column(name: "group_id", kind: .text), Column(name: "parent_id", kind: .text),
      Column(name: "estimate_minutes", kind: .int), Column(name: "planned_start", kind: .text),
      Column(name: "planned_minutes", kind: .int), Column(name: "deadline", kind: .text),
      Column(name: "done", kind: .bool), Column(name: "last_touched", kind: .text),
      Column(name: "reminder_key", kind: .text), Column(name: "notes", kind: .text),
      Column(name: "important", kind: .bool), Column(name: "completed_at", kind: .text),
      Column(name: "reminder_list_id", kind: .text, local: true),
    ], ordered: true)
  static let tag = Table(
    name: "task_tag",
    columns: [Column(name: "task_id", kind: .text), Column(name: "name", kind: .text)])
  static let event = Table(
    name: "event",
    columns: [
      Column(name: "title", kind: .text), Column(name: "start", kind: .text),
      Column(name: "minutes", kind: .int), Column(name: "kind", kind: .text),
      Column(name: "all_day", kind: .bool),
    ])
  static let block = Table(
    name: "time_block",
    columns: [
      Column(name: "project_id", kind: .text), Column(name: "group_id", kind: .text),
      Column(name: "start", kind: .text), Column(name: "minutes", kind: .int),
    ])
  /// `every` with `unit`, or `weekdays`. They only make sense together.
  static let habit = Table(
    name: "habit",
    columns: [
      Column(name: "task_id", kind: .text), Column(name: "every", kind: .int),
      Column(name: "unit", kind: .text), Column(name: "weekdays", kind: .text),
      Column(name: "since", kind: .text),
    ], whole: true)
  static let habitEntry = Table(
    name: "habit_entry",
    columns: [Column(name: "task_id", kind: .text), Column(name: "day", kind: .text)])
  static let note = Table(
    name: "note",
    columns: [Column(name: "text", kind: .text), Column(name: "project_id", kind: .text)],
    ordered: true)
  static let time = Table(
    name: "time_entry",
    columns: [
      Column(name: "task_id", kind: .text), Column(name: "day", kind: .text),
      Column(name: "started_at", kind: .text), Column(name: "seconds", kind: .real),
      Column(name: "countdown_id", kind: .text), Column(name: "edited", kind: .bool),
    ], whole: true, growing: "seconds")
  static let timer = Table(
    name: "timer",
    columns: [
      Column(name: "task_id", kind: .text), Column(name: "step_id", kind: .text),
      Column(name: "planned_seconds", kind: .real), Column(name: "elapsed_seconds", kind: .real),
      Column(name: "running_since", kind: .text), Column(name: "away_since", kind: .text),
      Column(name: "device_id", kind: .text), Column(name: "countdown_id", kind: .text),
    ], whole: true)
  static let setting = Table(name: "setting", columns: [Column(name: "value", kind: .text)])
  static let dismissed = Table(name: "dismissed_day", columns: [])
  static let hidden = Table(name: "hidden_reminder", columns: [])

  static let tables = [
    project, group, task, tag, event, block, habit, habitEntry, note, time, timer, setting, dismissed,
    hidden,
  ]
  static let named = Dictionary(uniqueKeysWithValues: tables.map { ($0.name, $0) })
}

nonisolated struct Row: Equatable {
  var id: String
  var values: [String: Value]
  subscript(_ name: String) -> Value { values[name] ?? .null }
}

/// Dates as people and other programs can read them.
nonisolated struct DateFormat {
  /// Days are always written in the Gregorian calendar, whatever the user's Mac shows.
  private let calendar: Calendar
  init(_ calendar: Calendar) {
    var gregorian = Calendar(identifier: .gregorian)
    gregorian.timeZone = calendar.timeZone
    self.calendar = gregorian
  }
  static func milliseconds(_ date: Date) -> Int { Int((date.timeIntervalSince1970 * 1000).rounded()) }

  /// An exact moment in UTC, such as 2026-12-25T09:30:00.000Z.
  static func instant(_ date: Date) -> String {
    let ms = milliseconds(date)
    let (days, rest) = ms.quotientAndRemainderFloored(86_400_000)
    // Days to a date by arithmetic, as a formatter would be slow for years of logged time.
    let z = days + 719468
    let era = z.quotientAndRemainderFloored(146097)
    let doe = era.1
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    let mp = (5 * doy + 2) / 153
    let month = mp < 10 ? mp + 3 : mp - 9
    let year = yoe + era.0 * 400 + (month <= 2 ? 1 : 0)
    func pad(_ n: Int, _ width: Int) -> String {
      let s = String(n)
      return String(repeating: "0", count: max(0, width - s.count)) + s
    }
    return pad(year, 4) + "-" + pad(month, 2) + "-" + pad(doy - (153 * mp + 2) / 5 + 1, 2) + "T"
      + pad(rest / 3_600_000, 2) + ":" + pad(rest / 60_000 % 60, 2) + ":"
      + pad(rest / 1000 % 60, 2) + "." + pad(rest % 1000, 3) + "Z"
  }
  static func instant(_ text: String) -> Date? {
    let c = Array(text.utf8)
    func number(_ range: Range<Int>) -> Int? {
      range.reduce(Optional(0)) { total, i in
        guard let total, (48...57).contains(c[i]) else { return nil }
        return total * 10 + Int(c[i] - 48)
      }
    }
    if c.count == 24, c[10] == 84, c[19] == 46, c[23] == 90, let y = number(0..<4),
      let m = number(5..<7), let d = number(8..<10), let h = number(11..<13),
      let min = number(14..<16), let s = number(17..<19), let ms = number(20..<23),
      (1...12).contains(m), (1...31).contains(d), h < 24, min < 60, s < 60
    {
      let year = m <= 2 ? y - 1 : y
      let era = year.quotientAndRemainderFloored(400)
      let doy = (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + d - 1
      let doe = era.1 * 365 + era.1 / 4 - era.1 / 100 + doy
      let days = era.0 * 146097 + doe - 719468
      let total = (((days * 24 + h) * 60 + min) * 60 + s) * 1000 + ms
      let date = Date(timeIntervalSince1970: Double(total) / 1000)
      // Rejects days that do not exist, such as February 30.
      return instant(date) == text ? date : nil
    }
    return (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
      ?? (try? Date(text, strategy: .iso8601))
  }

  /// A day without a time, such as 2026-12-25. It stays the same day in every time zone.
  func day(_ date: Date) -> String {
    let c = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
  }
  /// A day, with the local time if there is one, such as 2026-12-25T15:00:00.
  func deadline(_ date: Date) -> String {
    let c = calendar.dateComponents([.hour, .minute, .second], from: date)
    return calendar.startOfDay(for: date) == date
      ? day(date) : day(date) + String(format: "T%02d:%02d:%02d", c.hour!, c.minute!, c.second!)
  }
  /// Reads a day with or without a local time.
  func local(_ text: String) -> Date? {
    let halves = text.split(separator: "T", omittingEmptySubsequences: false)
    let days = halves[0].split(separator: "-").map { Int($0) ?? -1 }
    guard days.count == 3, (1...9999).contains(days[0]),
      let noon = calendar.date(
        from: DateComponents(year: days[0], month: days[1], day: days[2], hour: 12)),
      day(noon) == String(format: "%04d-%02d-%02d", days[0], days[1], days[2])
    else { return nil }
    guard halves.count > 1 else { return calendar.startOfDay(for: noon) }
    let time = halves[1].split(separator: ":").map { Int($0) ?? -1 }
    guard halves.count == 2, (2...3).contains(time.count), (0...23).contains(time[0]),
      time.dropFirst().allSatisfy((0...59).contains)
    else { return nil }
    return calendar.date(
      bySettingHour: time[0], minute: time[1], second: time.count > 2 ? time[2] : 0, of: noon)
  }
}
nonisolated extension Int {
  fileprivate func quotientAndRemainderFloored(_ n: Int) -> (Int, Int) {
    let r = self % n
    return r < 0 ? (self / n - 1, r + n) : (self / n, r)
  }
}
nonisolated extension UUID {
  /// The same text gives the same ID on every device.
  init(stable text: String) {
    var b = Array(SHA256.hash(data: Data(text.utf8)).prefix(16))
    b[6] = b[6] & 0x0f | 0x80
    b[8] = b[8] & 0x3f | 0x80
    self.init(
      uuid: (
        b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13],
        b[14], b[15]
      ))
  }
}
