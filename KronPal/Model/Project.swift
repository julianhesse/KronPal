import Foundation

nonisolated struct Project: Codable, Identifiable, Equatable {
  var id = UUID()
  var name: String
  var color: Hue
  var deadline: Date?
  /// When it was archived, nil while it is in use.
  var archived: Date?
  var groups: [TaskGroup] = [TaskGroup(name: "Tasks")]
}
nonisolated struct TaskGroup: Codable, Identifiable, Equatable {
  var id = UUID()
  var name: String
  var archived: Date?
}
