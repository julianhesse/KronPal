import Foundation

/// Tags are plain names that only exist on tasks. Upper and lower case do not matter.
nonisolated enum Tag {
  static let longest = 50

  /// The same for all spellings that count as one tag, on every device.
  static func key(_ name: String) -> String {
    // Upper case first, as "ß" and "SS" or the two small sigmas only meet there.
    name.uppercased().lowercased().precomposedStringWithCanonicalMapping
  }
  /// Nil if nothing is left of it.
  static func clean(_ text: String) -> String? {
    let words = text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
    let name = words.joined(separator: " ").replacingOccurrences(of: ",", with: "")
      .drop { $0 == "#" || $0 == " " }
    return name.isEmpty
      ? nil
      : String(name).trimmingCharacters(in: .whitespaces).precomposedStringWithCanonicalMapping
  }
  /// What was typed into a field for tags.
  static func split(_ text: String) -> [String] {
    text.components(separatedBy: CharacterSet(charactersIn: ",").union(.newlines)).compactMap {
      clean($0).flatMap { clean(String($0.prefix(longest))) }
    }
  }
  /// Each tag once, in the same order on every device. The first spelling counts.
  static func tidy(_ names: [String]) -> [String] {
    var seen: Set<String> = []
    return names.compactMap(clean).map { (key($0), $0) }.filter { seen.insert($0.0).inserted }
      .sorted { $0.0 < $1.0 }.map(\.1)
  }
  /// Repeats an edit on tags that may have changed since, so both changes survive.
  static func change(_ now: [String], from old: [String], to new: [String]) -> [String] {
    guard old != new else { return now }
    func byKey(_ names: [String]) -> [String: String] {
      Dictionary(names.map { (key($0), $0) }, uniquingKeysWith: { first, _ in first })
    }
    let (before, after) = (byKey(old), byKey(new))
    // Another spelling is no new tag, so it only changes one that is still there.
    let kept = now.compactMap { name -> String? in
      guard let was = before[key(name)] else { return name }
      guard let wanted = after[key(name)] else { return nil }
      return name == was ? wanted : name
    }
    return tidy(kept + new.filter { before[key($0)] == nil })
  }
}

/// A tag with the task it is on, as tags have a table of their own.
nonisolated struct OwnedTag: Equatable {
  var taskID: UUID
  var name: String
  /// Two devices that add the same tag create the same row.
  var id: UUID { UUID(stable: "tag:\(taskID.uuidString):\(Tag.key(name))") }
}

nonisolated extension Journal {
  var ownedTags: [OwnedTag] {
    tasks.flatMap { task in task.tags.map { OwnedTag(taskID: task.id, name: $0) } }
  }
}

/// A tag with how many open tasks have it.
struct TagCount: Identifiable, Equatable {
  let name: String
  var open: Int
  var id: String { Tag.key(name) }
}

extension Store {
  /// All tags in use, in alphabetical order. One that is still being typed does not count yet, and
  /// neither do those that only archived tasks have.
  var tags: [TagCount] {
    let tasks = data.tasks  // Read first so views keep observing the data when the cache is warm.
    if let tagCache, tagCache.draft == draftID { return tagCache.tags }
    var found: [String: TagCount] = [:]
    let archive = data.archive
    for task in tasks
    where task.id != draftID && !task.tags.isEmpty && !archive.contains(task) {
      for (name, key) in zip(task.tags, searchIndex.text(of: task).tags) {
        found[key, default: TagCount(name: name, open: 0)].open += task.done ? 0 : 1
      }
    }
    let result = found.values.sorted {
      let order = $0.name.localizedStandardCompare($1.name)
      return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
    }
    tagCache = (draftID, result)
    return result
  }
  /// Uses the spelling that is already there, so "Work" and "work" do not end up side by side.
  func known(_ names: [String]) -> [String] {
    guard !names.isEmpty else { return [] }
    let known = Dictionary(uniqueKeysWithValues: tags.map { ($0.id, $0.name) })
    return Tag.tidy(names.map { name in Tag.clean(name).flatMap { known[Tag.key($0)] } ?? name })
  }
  /// Renames a tag on all tasks, also archived ones, or removes it. Renamed to another tag, the two become one.
  func renameTag(_ name: String, to new: String?) {
    let key = Tag.key(name)
    let target = new.map(Tag.split)
    // An empty name would remove the tag, which nobody asked for.
    if let target, target.count != 1 { return }
    undoable(target == nil ? "Remove Tag" : "Rename Tag") {
      var copy = data
      // This is no work on the tasks, so they do not count as touched.
      for i in copy.tasks.indices where copy.tasks[i].tags.contains(where: { Tag.key($0) == key }) {
        copy.tasks[i].tags = Tag.tidy(
          (target ?? []) + copy.tasks[i].tags.filter { Tag.key($0) != key })
      }
      // Tasks that already had the other tag get the new spelling as well.
      if let name = target?.first {
        for i in copy.tasks.indices {
          for n in copy.tasks[i].tags.indices where Tag.key(copy.tasks[i].tags[n]) == Tag.key(name) {
            copy.tasks[i].tags[n] = name
          }
        }
      }
      data = copy
    }
  }

}
