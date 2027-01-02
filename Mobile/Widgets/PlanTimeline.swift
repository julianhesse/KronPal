import AppIntents
import SwiftUI
import WidgetKit

/// The plan at one moment.
struct PlanEntry: TimelineEntry {
  nonisolated let date: Date
  let store: Store
  let ahead: Double
  /// For widgets about a project.
  var project: UUID?
  /// Brings the widget to the top of a Smart Stack.
  nonisolated let relevance: TimelineEntryRelevance?

  init(
    date: Date, store: Store, ahead: Double, project: UUID? = nil,
    relevance: TimelineEntryRelevance? = nil
  ) {
    (self.date, self.store, self.ahead) = (date, store, ahead)
    (self.project, self.relevance) = (project, relevance)
  }
  /// Turns a time of the plan into one the system can count down to.
  func real(_ date: Date) -> Date { date.addingTimeInterval(-ahead) }
}

extension PlanSnapshot {
  /// Made-up data for the widget gallery.
  static var sample: PlanSnapshot { PlanSnapshot(.demo()) }

  func entry(at date: Date, project: UUID? = nil) -> PlanEntry {
    PlanEntry(date: date, store: store(at: date), ahead: ahead, project: project)
  }
  /// Now and every moment at which something changes by itself: the timer ends, an event comes
  /// closer, something begins, or a new day starts. `step` adds more in between for widgets that
  /// show the time themselves.
  func entries(from now: Date, step: Double?, project: UUID? = nil) -> [PlanEntry] {
    let store = store(at: now)
    func real(_ date: Date) -> Date { date.addingTimeInterval(-ahead) }
    var dates: [Date] = [real(store.day(1))]
    if let end = store.timerEnd { dates.append(real(end)) }
    for item in store.agenda(on: store.today) where !item.allDay {
      dates += [real(item.start), real(item.end)]
    }
    for (_, leave) in store.departures { dates += [real(leave), real(leave) - LeaveSoon.lead] }
    if let step {
      // Whole minutes, so that the numbers agree with the clock.
      let first = (now.timeIntervalSinceReferenceDate / step).rounded(.down) * step
      dates += (1...60).map { Date(timeIntervalSinceReferenceDate: first + Double($0) * step) }
    }
    let limit = step.map { now + $0 * 60 } ?? now + 86400
    let later = Set(dates).filter { $0 > now && $0 <= limit }.sorted().prefix(100)
    return ([now] + later).map { entry(at: $0, project: project) }
  }
}

/// What makes a widget worth showing first.
nonisolated enum PlanTopic { case timer, leave }
extension PlanEntry {
  func relevant(for topic: PlanTopic?) -> PlanEntry {
    guard let topic else { return self }
    let score: Float =
      switch topic {
      case .timer: store.running ? 80 : store.current != nil ? 40 : 0
      case .leave: store.leavingSoon != nil ? 100 : store.nextEvent != nil ? 20 : 0
      }
    return PlanEntry(
      date: date, store: store, ahead: ahead, project: project,
      relevance: TimelineEntryRelevance(score: score))
  }
}

struct PlanProvider: TimelineProvider {
  var topic: PlanTopic?
  /// Seconds between updates, for widgets that show the time of day or minutes.
  var step: Double?
  nonisolated func placeholder(in context: Context) -> PlanEntry {
    MainActor.assumeIsolated { PlanSnapshot.sample.entry(at: .now) }
  }
  nonisolated func getSnapshot(
    in context: Context, completion: @escaping @Sendable (PlanEntry) -> Void
  ) {
    let isPreview = context.isPreview
    Task { @MainActor in
      let plan = isPreview ? .sample : PlanSnapshot.read() ?? PlanSnapshot()
      completion(plan.entry(at: .now))
    }
  }
  nonisolated func getTimeline(
    in context: Context, completion: @escaping @Sendable (Timeline<PlanEntry>) -> Void
  ) {
    let (step, topic) = (step, topic)
    Task { @MainActor in
      let plan = PlanSnapshot.read() ?? PlanSnapshot()
      let entries = plan.entries(from: .now, step: step).map { $0.relevant(for: topic) }
      completion(Timeline(entries: entries, policy: .atEnd))
    }
  }
}

// MARK: Parts

extension Color {
  /// Text on a picture or a tinted widget needs the color of the system.
  static func fitting(_ color: Color, _ mode: WidgetRenderingMode) -> Color {
    mode == .fullColor ? color : .primary
  }
}

extension View {
  /// KronPal is always dark, also while the iPhone is light.
  func onBlack() -> some View { foregroundStyle(.white).environment(\.colorScheme, .dark) }
}

/// The time left, counting by itself.
struct CountdownText: View {
  let entry: PlanEntry
  var body: some View {
    let store = entry.store
    if let end = store.timerEnd {
      let end = entry.real(end)
      if store.remaining > 0 {
        Text(timerInterval: (entry.timerRange?.lowerBound ?? entry.date)...end, countsDown: true, showsHours: false)
      } else {
        Text("+\(Text(timerInterval: end...end.addingTimeInterval(86400), countsDown: false, showsHours: false))")
      }
    } else {
      Text(store.timerText)
    }
  }
}

/// A ring that empties by itself while the timer runs.
struct CountdownRing: View {
  /// Nil while it stands still.
  let range: ClosedRange<Date>?
  let fraction: Double
  var color: Color = KP.focus
  var track: Color = KP.control
  var width: CGFloat = 8
  var body: some View {
    ZStack {
      if let range, range.upperBound > .now {
        ProgressView(timerInterval: range, countsDown: true) {
          EmptyView()
        } currentValueLabel: {
          EmptyView()
        }.progressViewStyle(.circular).tint(color)
      } else {
        Circle().inset(by: width / 2).stroke(track, lineWidth: width)
        Circle().inset(by: width / 2).trim(from: 0, to: fraction)
          .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round))
          .rotationEffect(.degrees(-90))
      }
    }
  }
}
extension PlanEntry {
  var timerRange: ClosedRange<Date>? {
    store.timerEnd.map { real($0).addingTimeInterval(-max(1, store.planned))...real($0) }
  }
}

/// The ring with the button to pause in it.
struct TimerButton: View {
  let entry: PlanEntry
  let size: CGFloat
  var body: some View {
    let running = entry.store.running
    let color = running ? KP.focus : KP.warning
    ZStack {
      CountdownRing(
        range: entry.timerRange, fraction: entry.store.fraction, color: color, width: size * 0.11)
      Button(intent: ToggleTimerIntent(entry.store.timerID, pause: running)) {
        Image(systemName: running ? "pause.fill" : "play.fill")
          .font(.system(size: size * 0.26, weight: .bold)).foregroundStyle(.black)
          .frame(width: size * 0.62, height: size * 0.62).background(KP.focus, in: Circle())
      }.buttonStyle(.plain).accessibilityLabel(running ? "Pause" : "Resume")
    }.frame(width: size, height: size)
  }
}
