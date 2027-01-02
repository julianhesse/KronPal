import SwiftUI

#if os(macOS)
  import AppKit
#elseif os(iOS)
  import AVFoundation
#elseif os(watchOS)
  import WatchKit
#endif

extension KP {
  /// Leaves the animation out for people who turned on Reduce Motion.
  static func motion(_ animation: Animation) -> Animation? {
    #if os(macOS)
      return NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : animation
    #elseif os(watchOS)
      return WKAccessibilityIsReduceMotionEnabled() ? nil : animation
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
    #elseif os(iOS)
      let file = style == .marimba ? nil : style.file(cue)
      play(file.map { try? Data(contentsOf: $0) } ?? Chime.wav(cue))
    #endif
  }
  static func play(_ reminder: ReminderSound) {
    #if os(macOS)
      play(reminder.sound)
    #elseif os(iOS)
      play(reminder.file)
    #elseif os(watchOS)
      tap(.reminder)
    #endif
  }

  static func play(_ alarm: AlarmSound) {
    #if os(macOS)
      ringing = alarm.sound
      play(ringing)
    #elseif os(iOS)
      tap(.alarm)
      play(alarm.file)
      ringing = playing
    #elseif os(watchOS)
      tap(.alarm)
    #endif
  }
  /// Leaves any other sound alone.
  static func stopAlarm() {
    #if os(macOS)
      ringing?.stop()
      ringing = nil
    #elseif os(iOS)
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
    private enum Pattern { case alignment, levelChange, reminder, alarm }
    #if os(iOS)
      private static var ringing: AVAudioPlayer?
      private static var playing: AVAudioPlayer?
      private static func play(_ file: URL?) { play(file.flatMap { try? Data(contentsOf: $0) }) }
      private static func play(_ data: Data?) {
        playing?.stop()
        // Follows the silent switch and leaves music playing.
        try? AVAudioSession.sharedInstance().setCategory(.ambient, options: .mixWithOthers)
        playing = data.flatMap { try? AVAudioPlayer(data: $0) }
        playing?.play()
      }
      private static func tap(_ pattern: Pattern) {
        switch pattern {
        case .alignment: UISelectionFeedbackGenerator().selectionChanged()
        case .levelChange: UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .reminder, .alarm: UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
      }
    #elseif os(watchOS)
      private static func tap(_ pattern: Pattern) {
        let haptic: WKHapticType =
          switch pattern {
          case .alignment: .click
          case .levelChange: .success
          case .reminder, .alarm: .notification
          }
        WKInterfaceDevice.current().play(haptic)
      }
    #endif
  #endif
}
