import SwiftUI

/// What a sound is for. Steps climb the scale.
nonisolated enum SoundCue {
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
  var file: URL? { Bundle.main.url(forResource: "reminder-\(rawValue)", withExtension: "m4a") }
  #if os(macOS)
    var sound: NSSound? { file.flatMap { NSSound(contentsOf: $0, byReference: false) } }
  #endif
}

/// Made by Tools/make-sounds.py, like the other sounds.
nonisolated enum AlarmSound: String, Codable, CaseIterable {
  case stride, lark, conga, sail, prism
  static let standard = Self.stride
  /// Seconds between two rings to pick from in Settings.
  static let delays = [30, 60, 120, 300, 600]

  var name: String {
    switch self {
    case .stride: "Stride"
    case .lark: "Skylark"
    case .conga: "Conga"
    case .sail: "Sail"
    case .prism: "Prism"
    }
  }
  var detail: String {
    switch self {
    case .stride: "Brisk plucked strings"
    case .lark: "Airy flute call"
    case .conga: "Syncopated hand drums"
    case .sail: "Three swelling chords"
    case .prism: "Dancing glass bars"
    }
  }
  var file: URL? { Bundle.main.url(forResource: "alarm-\(rawValue)", withExtension: "m4a") }
  #if os(macOS)
    var sound: NSSound? { file.flatMap { NSSound(contentsOf: $0, byReference: false) } }
  #endif
}
