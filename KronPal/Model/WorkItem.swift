import Foundation

nonisolated struct WorkItem: Codable, Identifiable, Equatable {
  var id = UUID()
  var title: String
  var projectID: UUID?
  var groupID: UUID?
  var parentID: UUID?
  static let defaultEstimate = 30
  var estimate = defaultEstimate
  var start: Date?
  var duration: Int?
  var deadline: Date?
  private(set) var done = false
  var touched: Date
  /// Identifies the reminder on all devices.
  var reminderID: String?
  /// The Apple Reminders list it came from.
  var listID: String?
  var notes = ""
  /// Kept tidy, see `Tag`.
  var tags: [String] = []
  var important = false
  /// When it was done. Nil while it is open, and if nobody knows.
  private(set) var completed: Date?
  var minutes: Int { duration ?? estimate }

  mutating func setDone(_ done: Bool, at date: Date? = nil) {
    self.done = done
    // As exact as in the database, so it is still the same after loading it again.
    completed =
      done ? date.map { Date(timeIntervalSince1970: Double(DateFormat.milliseconds($0)) / 1000) } : nil
  }

  /// Takes back an edit. Unlike a new edit, it leaves alone what has changed again since. Fields that
  /// only make sense together are taken back together. The group can also differ because it follows a
  /// parent or was deleted, which is no edit of this task.
  mutating func revert(from edited: WorkItem, to old: WorkItem, groupFollows: Bool) {
    func take<T: Equatable>(_ field: WritableKeyPath<WorkItem, T>) {
      if self[keyPath: field] == edited[keyPath: field] {
        self[keyPath: field] = old[keyPath: field]
      }
    }
    if (projectID, parentID) == (edited.projectID, edited.parentID),
      groupFollows || groupID == edited.groupID,
      (old.projectID, old.groupID, old.parentID)
        != (edited.projectID, edited.groupID, edited.parentID)
    {
      (projectID, groupID, parentID) = (old.projectID, old.groupID, old.parentID)
    }
    if (start, duration) == (edited.start, edited.duration) {
      (start, duration) = (old.start, old.duration)
    }
    take(\.title)
    take(\.estimate)
    take(\.deadline)
    if (done, completed) == (edited.done, edited.completed) {
      (done, completed) = (old.done, old.completed)
    }
    take(\.touched)
    take(\.reminderID)
    take(\.listID)
    take(\.notes)
    take(\.important)
    tags = Tag.change(tags, from: edited.tags, to: old.tags)
  }
  /// Repeats an edit on this task. Fields the edit left alone keep what they have now, so changes
  /// made elsewhere in the meantime survive.
  mutating func apply(from old: WorkItem, to new: WorkItem) {
    func take<T: Equatable>(_ field: WritableKeyPath<WorkItem, T>) {
      if old[keyPath: field] != new[keyPath: field] { self[keyPath: field] = new[keyPath: field] }
    }
    take(\.title)
    take(\.projectID)
    take(\.groupID)
    take(\.parentID)
    take(\.estimate)
    take(\.start)
    take(\.duration)
    take(\.deadline)
    if (old.done, old.completed) != (new.done, new.completed) {
      (done, completed) = (new.done, new.completed)
    }
    take(\.touched)
    take(\.reminderID)
    take(\.listID)
    take(\.important)
    tags = Tag.change(tags, from: old.tags, to: new.tags)
    if old.notes != new.notes {
      // Text written elsewhere in the meantime is worth more than a tidy note.
      let isLost = notes != old.notes && notes != new.notes && !notes.isEmpty
      notes = isLost ? TextEdits.join(new.notes, notes) : new.notes
    }
  }

  init(
    id: UUID = UUID(), title: String, projectID: UUID? = nil, groupID: UUID? = nil,
    parentID: UUID? = nil, estimate: Int = defaultEstimate, start: Date? = nil,
    duration: Int? = nil, deadline: Date? = nil, done: Bool = false, completed: Date? = nil,
    touched: Date, reminderID: String? = nil, listID: String? = nil, notes: String = "",
    tags: [String] = [], important: Bool = false
  ) {
    self.id = id
    self.title = title
    self.projectID = projectID
    self.groupID = groupID
    self.parentID = parentID
    self.estimate = estimate
    self.start = start
    self.duration = duration
    self.deadline = deadline
    self.touched = touched
    self.reminderID = reminderID
    self.listID = listID
    self.notes = notes
    self.tags = Tag.tidy(tags)
    self.important = important
    setDone(done, at: completed)
  }
}
nonisolated extension WorkItem {
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      id: try c.decode(UUID.self, forKey: .id), title: try c.decode(String.self, forKey: .title),
      projectID: try c.decodeIfPresent(UUID.self, forKey: .projectID),
      groupID: try c.decodeIfPresent(UUID.self, forKey: .groupID),
      parentID: try c.decodeIfPresent(UUID.self, forKey: .parentID),
      estimate: try c.decode(Int.self, forKey: .estimate),
      start: try c.decodeIfPresent(Date.self, forKey: .start),
      duration: try c.decodeIfPresent(Int.self, forKey: .duration),
      deadline: try c.decodeIfPresent(Date.self, forKey: .deadline),
      done: try c.decode(Bool.self, forKey: .done),
      completed: try c.decodeIfPresent(Date.self, forKey: .completed),
      touched: try c.decode(Date.self, forKey: .touched),
      reminderID: try c.decodeIfPresent(String.self, forKey: .reminderID),
      listID: try c.decodeIfPresent(String.self, forKey: .listID),
      // Files from before there was a database have none of these.
      notes: try c.decodeIfPresent(String.self, forKey: .notes) ?? "",
      tags: try c.decodeIfPresent([String].self, forKey: .tags) ?? [],
      important: try c.decodeIfPresent(Bool.self, forKey: .important) ?? false)
  }
}
