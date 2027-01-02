#if os(iOS)
  import ActivityKit
  import Foundation

  /// The timer in the Dynamic Island and on the Lock Screen.
  nonisolated struct TimerActivity: ActivityAttributes {
    struct Leave: Codable, Hashable {
      var id: UUID
      var title: String
      var hue: Int
      /// When to go, and when it starts.
      var leave: Date
      var start: Date
    }
    struct Next: Codable, Hashable {
      var id: UUID
      var title: String
      var hue: Int
    }
    enum Phase: Equatable { case running, paused, overtime, leave, finished }
    struct ContentState: Codable, Hashable {
      /// Its buttons only work as long as this is the timer.
      var timer: UUID?
      var title: String
      var hue: Int
      var planned: Double
      /// Seconds left while it is paused. Negative in overtime.
      var left: Double
      /// When the time is over. Nil while it is paused.
      var end: Date?
      var leave: Leave?
      /// Minutes of focus, once the task is finished.
      var focused: Int?
      var next: Next?
      /// Seconds the clock of the demo is ahead.
      var ahead: Double = 0
    }
  }

  nonisolated extension TimerActivity.ContentState {
    /// The system draws the activity again when it gets stale. So it can change by itself once, also
    /// while the app sleeps. Leaving matters most. When the time is over before that, the text goes
    /// on by itself, see `endsUnseen`.
    func stale(after date: Date) -> Date? {
      guard focused == nil else { return nil }
      return [takeover, end].compactMap { $0 }.first { $0 > date }
    }
    /// When leaving takes the place of the timer.
    private var takeover: Date? { leave.map { $0.leave - LeaveSoon.lead } }
    /// The time is over before the system draws it again.
    var endsUnseen: Bool {
      guard let end, let takeover else { return false }
      return end < takeover
    }
    func phase(at date: Date) -> TimerActivity.Phase {
      if focused != nil { return .finished }
      if let leave, date >= leave.leave - LeaveSoon.lead, date < leave.start { return .leave }
      guard let end else { return .paused }
      return date >= end ? .overtime : .running
    }
    /// The range a ring or bar empties in.
    var range: ClosedRange<Date>? { end.map { $0.addingTimeInterval(-max(1, planned))...$0 } }
    var fraction: Double { planned > 0 ? min(1, max(0, left / planned)) : 0 }
  }

  extension TimerActivity.ContentState {
    /// Nil when there is nothing to show. Times are those of the iPhone, also in the demo.
    init?(_ store: Store, ahead: Double, dismissedLeaves: Set<UUID>) {
      func real(_ date: Date) -> Date { date.addingTimeInterval(-ahead) }
      if let task = store.current {
        let coming = store.departures.first { !dismissedLeaves.contains($0.event.id) }
        self.init(
          timer: store.timerID, title: task.title, hue: store.hue(task), planned: store.planned,
          left: store.remaining.rounded(), end: store.timerEnd.map(real),
          leave: coming.map {
            TimerActivity.Leave(
              id: $0.event.id, title: $0.event.title, hue: store.hue($0.event),
              leave: real($0.leave), start: real($0.event.start))
          }, ahead: ahead)
      } else if let task = store.lastCompleted {
        self.init(
          title: task.title, hue: store.hue(task), planned: 0, left: 0,
          focused: Int((store.invested(task.id, on: store.today) / 60).rounded()),
          next: store.nextTask.map {
            TimerActivity.Next(id: $0.id, title: $0.title, hue: store.hue($0))
          }, ahead: ahead)
      } else {
        return nil
      }
    }
    /// The end moves by fractions of a second each time it is calculated.
    func isSame(as other: Self?) -> Bool {
      guard var other else { return false }
      if let end, let theirs = other.end, abs(end.timeIntervalSince(theirs)) < 1 {
        (other.end, other.left) = (end, left)
      }
      // The demo clock drifts as well.
      if abs(ahead - other.ahead) < 1 { other.ahead = ahead }
      if var mine = leave, let theirs = other.leave, abs(mine.leave.timeIntervalSince(theirs.leave)) < 1 {
        (mine.leave, mine.start) = (theirs.leave, theirs.start)
        if mine == theirs { other.leave = leave }
      }
      return self == other
    }
  }

  extension Store {
    fileprivate func hue(_ task: WorkItem) -> Int {
      project(task.projectID)?.color.rgb ?? source(task.listID).map(rgb) ?? Hue.blue.rgb
    }
    fileprivate func hue(_ event: Appointment) -> Int {
      source(event.calendarID).map(rgb) ?? Hue.purple.rgb
    }
    private func rgb(_ source: SyncSource) -> Int {
      data.sync.colors[source.id]?.rgb ?? source.color
    }
  }
#endif
