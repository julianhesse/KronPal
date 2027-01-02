import Foundation

/// What AI apps may do. Kept per journal and off until the user turns it on.
nonisolated struct AssistantSettings: Codable, Equatable {
  var enabled = false
  /// When off, events only show up as busy time without their name.
  var eventNames = false
  /// When off, notes only show up as existing.
  var taskNotes = false
}
nonisolated extension AssistantSettings {
  /// A setting that is missing, because it is newer than the file, must not reset the others.
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
    eventNames = try c.decodeIfPresent(Bool.self, forKey: .eventNames) ?? false
    taskNotes = try c.decodeIfPresent(Bool.self, forKey: .taskNotes) ?? false
  }
}
