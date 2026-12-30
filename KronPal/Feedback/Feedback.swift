import SwiftUI

#if os(macOS)
  import AppKit
#endif

extension KP {
  /// Leaves the animation out for people who turned on Reduce Motion.
  static func motion(_ animation: Animation) -> Animation? {
    #if os(macOS)
      return NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : animation
    #else
      return UIAccessibility.isReduceMotionEnabled ? nil : animation
    #endif
  }
}

/// What can be felt and heard. The trackpad only taps while a finger rests on it.
enum Feedback {
  static func snap() { tap(.alignment) }

  private static var streak = 0
  private static var last = Date.distantPast
  /// Several completions in a row climb up the scale. Without a style it stays silent.
  static func completed(
    _ item: WorkItem, finished: Celebration.Milestone?, style: SoundStyle?
  ) {
    tap(.levelChange)
    let now = Date()
    streak = now.timeIntervalSince(last) < 5 ? streak + 1 : 0
    last = now
    guard let style else { return }
    let step = min(streak, Chime.scale.count - 1)
    switch finished {
    case .project: play(style, .project)
    case .group: play(style, .group)
    case nil: play(style, item.parentID == nil ? .task(step) : .subtask(step))
    }
  }
  static func play(_ style: SoundStyle, _ cue: SoundCue) {
    #if os(macOS)
      play(style.sound(cue))
    #endif
  }
  static func play(_ reminder: ReminderSound) {
    #if os(macOS)
      play(reminder.sound)
    #endif
  }

  static func play(_ alarm: AlarmSound) {
    #if os(macOS)
      ringing = alarm.sound
      play(ringing)
    #endif
  }
  /// Leaves any other sound alone.
  static func stopAlarm() {
    #if os(macOS)
      ringing?.stop()
      ringing = nil
    #endif
  }

  #if os(macOS)
    private static var ringing: NSSound?
    /// Sounds stop when nothing holds on to them.
    private static var playing: NSSound?
    private static func play(_ sound: NSSound?) {
      playing?.stop()
      playing = sound
      playing?.play()
    }
    private static func tap(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
      NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
  #else
    private enum Pattern { case alignment, levelChange }
    private static func tap(_ pattern: Pattern) {}
  #endif
}

/// What a sound is for. Steps climb the scale.
enum SoundCue {
  case subtask(Int), task(Int), group, project
}

/// The sets to pick from in Settings. All but the marimba are files in the Sounds folder, made by
/// Tools/make-sounds.py.
nonisolated enum SoundStyle: String, Codable, CaseIterable {
  case marimba, felt, cedar, dew, porcelain, velvet

  var name: String {
    switch self {
    case .marimba: "Marimba"
    case .felt: "Felt Piano"
    case .cedar: "Cedar"
    case .dew: "Dew"
    case .porcelain: "Porcelain"
    case .velvet: "Velvet"
    }
  }
  var detail: String {
    switch self {
    case .marimba: "Short, soft notes"
    case .felt: "Warm, muted strings"
    case .cedar: "Dry wooden tap"
    case .dew: "Round water drop"
    case .porcelain: "Delicate ceramic ring"
    case .velvet: "Soft analog synth"
    }
  }
  func file(_ cue: SoundCue) -> URL? {
    let name =
      switch cue {
      case .subtask(let step): "subtask-\(step)"
      case .task(let step): "task-\(step)"
      case .group: "group"
      case .project: "project"
      }
    return Bundle.main.url(forResource: "\(rawValue)-\(name)", withExtension: "m4a")
  }
  #if os(macOS)
    func sound(_ cue: SoundCue) -> NSSound? {
      guard self == .marimba else {
        return file(cue).flatMap { NSSound(contentsOf: $0, byReference: false) }
      }
      return NSSound(data: Chime.wav(cue))
    }
  #endif
}

/// Calm chimes that say the timer still runs. Files in the Sounds folder, like the sets above.
nonisolated enum ReminderSound: String, Codable, CaseIterable {
  case bowl, clock, mist, willow, bronze
  static let standard = Self.bowl
  /// Minutes to pick from in Settings.
  static let intervals = [5, 10, 15, 20, 25, 30, 45, 60]

  var name: String {
    switch self {
    case .bowl: "Singing Bowl"
    case .clock: "Distant Clock"
    case .mist: "Mist"
    case .willow: "Willow"
    case .bronze: "Bronze Bell"
    }
  }
  var detail: String {
    switch self {
    case .bowl: "Warm, sustained ring"
    case .clock: "Two soft strokes"
    case .mist: "Slow, airy swell"
    case .willow: "Two muted wooden taps"
    case .bronze: "Deep bell, slow pulse"
    }
  }
  #if os(macOS)
    var sound: NSSound? {
      Bundle.main.url(forResource: "reminder-\(rawValue)", withExtension: "m4a")
        .flatMap { NSSound(contentsOf: $0, byReference: false) }
    }
  #endif
}

/// Short, soft notes, like a small marimba.
enum Chime {
  static func wav(_ cue: SoundCue) -> Data {
    switch cue {
    case .subtask(let step): wav([scale[step]])
    // A whole task gets a second note on top.
    case .task(let step): wav([scale[step], scale[step] + 7])
    case .group: wav([0, 4, 7, 12], gap: 0.09, tail: 0.9, decay: 6)
    case .project: wav([-12, -5, 0, 4, 7, 12, 16], gap: 0.12, tail: 1.6, decay: 3.5)
    }
  }

  /// Semitones of a pentatonic scale. Any of them sound good after each other.
  static let scale = [0, 2, 4, 7, 9, 12]

  /// A mono 16-bit WAV file with the notes shortly after each other.
  private static func wav(
    _ semitones: [Int], gap: Double = 0.075, tail: Double = 0.5, decay: Double = 11
  ) -> Data {
    let rate = 44_100
    let length = tail + gap * Double(semitones.count - 1)
    var samples = [Double](repeating: 0, count: Int(length * Double(rate)))
    for (i, semitone) in semitones.enumerated() {
      let pitch = 2 * Double.pi * 587.33 * pow(2, Double(semitone) / 12)
      for n in Int(Double(i) * gap * Double(rate))..<samples.count {
        let t = Double(n) / Double(rate) - Double(i) * gap
        // A short attack and a fade at the very end, so nothing clicks.
        let edge = min(1, max(0, t) / 0.004) * min(1, Double(samples.count - n) / 1_000)
        samples[n] +=
          0.14 * edge * (sin(pitch * t) * exp(-t * decay) + 0.25 * sin(pitch * 4 * t) * exp(-t * 45))
      }
    }
    var data = Data()
    func add<T: FixedWidthInteger>(_ value: T) {
      withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
    let size = UInt32(samples.count * 2)
    data.append(contentsOf: Array("RIFF".utf8))
    add(36 + size)
    data.append(contentsOf: Array("WAVEfmt ".utf8))
    add(UInt32(16))
    add(UInt16(1))
    add(UInt16(1))
    add(UInt32(rate))
    add(UInt32(rate * 2))
    add(UInt16(2))
    add(UInt16(16))
    data.append(contentsOf: Array("data".utf8))
    add(size)
    for sample in samples { add(Int16(max(-1, min(1, sample)) * 32_767)) }
    return data
  }
}

/// Gives a little under the pointer and springs back.
struct PressStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    Look(configuration: configuration)
  }
  private struct Look: View {
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false
    let configuration: Configuration
    var body: some View {
      let pressed = configuration.isPressed
      configuration.label
        .brightness(!enabled ? 0 : pressed ? -0.06 : hover ? 0.06 : 0)
        .opacity(enabled ? 1 : 0.4)
        .scaleEffect(pressed && KP.motion(.default) != nil ? 0.93 : 1)
        .animation(
          KP.motion(pressed ? .easeOut(duration: 0.08) : .spring(duration: 0.35, bounce: 0.5)),
          value: pressed
        )
        .animation(.easeOut(duration: 0.12), value: hover)
        .onHover { hover = $0 }
    }
  }
}

/// The circle that ticks a task off.
struct DoneMark: View {
  let done: Bool
  let color: Color
  var size: CGFloat = 16
  var weight = Font.Weight.regular
  /// Share of the subtasks that are done, drawn along the circle. Nil without subtasks.
  var part: Double?
  @State private var hover = false
  var body: some View {
    ZStack {
      Image(systemName: "circle").opacity(done ? 0 : (part ?? 0) > 0 ? 0.35 : 1).overlay {
        if let part, part > 0, !done {
          Circle().inset(by: size * 0.11).trim(from: 0, to: part)
            .stroke(color, style: StrokeStyle(lineWidth: size * 0.15, lineCap: .round))
            .rotationEffect(.degrees(-90))
            .animation(KP.motion(.smooth(duration: 0.35)), value: part)
        }
      }
      Image(systemName: "checkmark").font(.system(size: size / 2, weight: .bold))
        .opacity(hover && !done ? 0.7 : 0)
      Image(systemName: "checkmark.circle.fill").scaleEffect(done ? 1 : 0.2).opacity(done ? 1 : 0)
    }.font(.system(size: size, weight: weight)).foregroundStyle(color)
      .animation(KP.motion(.spring(duration: 0.35, bounce: 0.5)), value: done)
      .animation(.easeOut(duration: 0.12), value: hover)
      .burst(color, on: done ? 1 : 0)
      // Easier to hit than the circle alone, without taking more room.
      .padding(7).contentShape(Rectangle()).onHover { hover = $0 }.padding(-7)
  }
}

/// Dots that fly out from the edge and disappear. Nothing is drawn at 0 and 1.
private struct BurstShape: Shape {
  var progress: Double
  func path(in rect: CGRect) -> Path {
    guard progress > 0, progress < 1 else { return Path() }
    let side = min(rect.width, rect.height)
    let distance = side * (0.5 + 0.45 * progress)
    var path = Path()
    for i in 0..<8 {
      let angle = Double(i) / 8 * 2 * .pi - .pi / 2
      let size = side * (i.isMultiple(of: 2) ? 0.16 : 0.11) * sin(.pi * progress)
      path.addEllipse(
        in: CGRect(
          x: rect.midX + cos(angle) * distance - size / 2,
          y: rect.midY + sin(angle) * distance - size / 2, width: size, height: size))
    }
    return path
  }
}
private struct Burst: ViewModifier {
  let color: Color
  let count: Int
  @State private var fired = 0
  func body(content: Content) -> some View {
    content.overlay {
      Color.clear.keyframeAnimator(initialValue: 0.0, trigger: fired) { view, progress in
        view.overlay { BurstShape(progress: progress).fill(color) }
      } keyframes: { _ in
        MoveKeyframe(0)
        CubicKeyframe(0.75, duration: 0.25)
        CubicKeyframe(1, duration: 0.25)
      }.allowsHitTesting(false).accessibilityHidden(true)
    }.onChange(of: count) { old, new in
      if new > old, KP.motion(.default) != nil { fired += 1 }
    }
  }
}
/// Springs in with a burst when it appears.
private struct PopIn: ViewModifier {
  let color: Color
  @State private var shown = false
  func body(content: Content) -> some View {
    content.scaleEffect(shown || KP.motion(.default) == nil ? 1 : 0.55)
      .burst(color, on: shown ? 1 : 0)
      .onAppear {
        withAnimation(KP.motion(.spring(duration: 0.5, bounce: 0.45))) { shown = true }
      }
  }
}
extension View {
  /// Fires whenever the count goes up.
  func burst(_ color: Color, on count: Int) -> some View {
    modifier(Burst(color: color, count: count))
  }
  func popIn(_ color: Color) -> some View { modifier(PopIn(color: color)) }
}

/// Keeps tasks that were just ticked off in their list for a moment, so the tick can be seen and
/// taken back. They leave together, so rows never move while several are ticked off in a row.
@Observable final class DoneLinger {
  struct Held {
    let id: UUID
    let list: String
    let index: Int
    let detail: String?
    /// When it was last touched before it was ticked off.
    let touched: Date
    /// A habit loses its time when it is ticked off. Until it leaves, it is shown with it.
    let start: Date?
    let duration: Int?
  }
  private(set) var held: [Held] = []
  @ObservationIgnored private var timer: Task<Void, Never>?

  /// Call right before the task is toggled. The index is its place among the shown rows.
  func willToggle(
    _ task: WorkItem, in list: String = "", at index: Int, detail: String? = nil,
    delay: Duration = .seconds(1.2)
  ) {
    held.removeAll { $0.id == task.id }
    if !task.done {
      held.append(
        Held(id: task.id, list: list, index: index, detail: detail, touched: task.touched,
          start: task.start, duration: task.duration))
    }
    timer?.cancel()
    timer = Task { [weak self] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled else { return }
      withAnimation(KP.motion(.smooth(duration: 0.35))) { self?.held = [] }
    }
  }
  func detail(_ id: UUID) -> String? { held.first { $0.id == id }?.detail }

  /// The open rows with the held ones back in their places.
  func rows<Row: Identifiable>(
    _ open: [Row], in list: String = "", store: Store, make: (WorkItem) -> Row
  ) -> [Row] where Row.ID == UUID {
    var result = open
    for item in held.filter({ $0.list == list }).sorted(by: { $0.index < $1.index }) {
      guard var task = store.task(item.id), store.ticked(task),
        !result.contains(where: { $0.id == task.id })
      else { continue }
      if task.start == nil { (task.start, task.duration) = (item.start, item.duration) }
      result.insert(make(task), at: min(item.index, result.count))
    }
    return result
  }
}
