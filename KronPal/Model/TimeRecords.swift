import Foundation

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
