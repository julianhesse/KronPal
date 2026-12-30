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
