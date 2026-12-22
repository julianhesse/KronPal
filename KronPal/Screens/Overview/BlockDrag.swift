import SwiftUI

/// A task block being moved or stretched. The task changes only when the drag ends.
@Observable final class BlockDrag {
  enum Mode { case move, top, bottom }
  struct Preview: Equatable {
    let task: UUID
    var start: Date
    var length: Int
    var end: Date { start.addingTimeInterval(Double(length) * 60) }
  }
  var preview: Preview?

  /// The new time after dragging by whole days and minutes, on quarter hours.
  static func result(
    of task: WorkItem, mode: Mode, days: Int, minutes: Double, calendar: Calendar
  ) -> Preview? {
    guard let start = task.start else { return nil }
    let begin =
      calendar.component(.hour, from: start) * 60 + calendar.component(.minute, from: start)
    func snap(_ minute: Double) -> Int { Int((minute / 15).rounded()) * 15 }
    switch mode {
    case .move:
      let minute = snap(Double(begin) + minutes)
      // Minutes past midnight carry over to the neighboring day.
      let carry = Int(floor(Double(minute) / 1440))
      let clock = minute - carry * 1440
      guard
        let day = calendar.date(
          byAdding: .day, value: days + carry, to: calendar.startOfDay(for: start)),
        let moved = calendar.date(
          bySettingHour: clock / 60, minute: clock % 60, second: 0, of: day)
      else { return nil }
      return Preview(task: task.id, start: moved, length: task.minutes)
    case .bottom:
      let end = snap(Double(begin + task.minutes) + minutes)
      return Preview(task: task.id, start: start, length: max(15, end - begin))
    case .top:
      let end = begin + task.minutes
      let minute = min(max(0, snap(Double(begin) + minutes)), end - 15)
      guard
        let moved = calendar.date(
          bySettingHour: max(0, minute) / 60, minute: max(0, minute) % 60, second: 0, of: start)
      else { return nil }
      return Preview(task: task.id, start: moved, length: end - max(0, minute))
    }
  }
}
