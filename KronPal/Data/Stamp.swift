import Foundation

/// Marks when and where a field was changed. Later changes sort after earlier ones as plain text:
/// `2026-12-25T09:30:00.000Z-0000-a1b2c3d4e5f6` is a time, a counter and the device.
///
/// A device never gives out a stamp older than one it has seen. So a change made after receiving
/// another one always wins over it, even if this device's clock is wrong.
struct StampClock {
  let device: String
  private(set) var last = ""
  init(device: String, last: String = "") {
    self.device = device
    self.last = last
  }

  /// For values nobody chose, such as those of an imported reminder. Any real change wins.
  static let base = "0"

  static func date(_ stamp: String) -> Date? { DateFormat.instant(String(stamp.prefix(24))) }

  mutating func next(_ now: Date) -> String {
    var time = DateFormat.instant(now)
    var count = 0
    let seen = String(last.prefix(24))
    if seen >= time {
      time = seen
      count = (Int(last.dropFirst(25).prefix(4), radix: 16) ?? 0) + 1
      if count > 0xffff, let date = DateFormat.instant(seen) {
        time = DateFormat.instant(date.addingTimeInterval(0.001))
        count = 0
      }
    }
    last = time + "-" + String(format: "%04x", count) + "-" + device
    return last
  }
  mutating func observe(_ stamp: String) {
    // Skip anything malformed, as it would be carried into every later stamp.
    if stamp > last, Self.date(stamp) != nil { last = stamp }
  }
}

/// A row as sent to other devices. Each field carries the stamp of its last change.
struct Record: Codable, Equatable {
  var table: String
  var id: String
  /// `deleted_at` is a field like any other, so deleting and restoring sync the same way.
  var values: [String: Value]
  var stamps: [String: String]

  /// `*` stands for all fields without a stamp of their own.
  func stamp(_ field: String) -> String { stamps[field] ?? stamps["*"] ?? StampClock.base }
  var isBase: Bool { stamps.values.allSatisfy { $0 == StampClock.base } }
}

/// Which edits a text already contains: for each device the stamp of its last one. This tells text
/// that was written after reading the other one from text written at the same time.
/// Kept among the stamps as `notes@a1b2c3d4e5f6`, so it travels with the row.
nonisolated struct TextEdits: Equatable {
  private static let start = "notes@"
  private(set) var last: [String: String]
  init(_ stamps: [String: String]) { last = stamps.filter { $0.key.hasPrefix(Self.start) } }

  static func note(_ stamp: String, by device: String, in stamps: inout [String: String]) {
    stamps[start + device] = stamp
  }
  func isAhead(of other: TextEdits) -> Bool {
    last.contains { $1 > other.last[$0] ?? "" }
  }
  func joined(_ other: TextEdits) -> [String: String] { last.merging(other.last, uniquingKeysWith: max) }

  /// The first text, followed by the paragraphs only the second one has. Both can already contain
  /// the same third text.
  static func join(_ first: String, _ second: String) -> String {
    let known = Set(first.components(separatedBy: "\n\n"))
    let new = second.components(separatedBy: "\n\n").filter { !$0.isEmpty && !known.contains($0) }
    return ((first.isEmpty ? [] : [first]) + new).joined(separator: "\n\n")
  }
  /// Both texts, the one with the newer stamp first. Every device gets the same result.
  static func join(_ a: (text: String, stamp: String), _ b: (text: String, stamp: String)) -> String {
    let (first, second) = (a.stamp, a.text) > (b.stamp, b.text) ? (a, b) : (b, a)
    return join(first.text, second.text)
  }
}
