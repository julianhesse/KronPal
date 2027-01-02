import SwiftUI

/// Editable copy of a task. Nothing reaches the store until `save`.
struct TaskDraft: Equatable {
  var taskID: UUID?
  /// The task as it was when editing began.
  private var original: WorkItem?
  var title = ""
  var projectID: UUID?
  var groupID: UUID?
  var parentID: UUID?
  var estimate = "30"
  var scheduled = false
  var start: Date
  /// Minutes blocked on the calendar.
  var length = 30 {
    didSet { if Int(estimate) == oldValue { estimate = String(length) } }
  }
  var due = false
  var deadline: Date
  /// Nil for a task that is done once.
  var rhythm: Rhythm?
  var lastDone: Day?
  var notes = ""
  var tags: [String] = []
  /// A tag that is still being typed.
  var newTag = ""
  var important = false
  /// Becomes time set aside for its project instead of a task. Only for new ones.
  var reserves = false
  private var oldRhythm: Rhythm?
  private var oldLastDone: Day?

  init(start: Date) {
    self.start = start
    deadline = start
  }
  init(_ task: WorkItem, store: Store) {
    taskID = task.id
    original = task
    title = task.title
    projectID = task.projectID
    groupID = task.groupID
    parentID = task.parentID
    estimate = String(task.estimate)
    scheduled = task.start != nil
    start = task.start ?? store.freeSlot(task.minutes)
    length = task.minutes
    due = task.deadline != nil
    deadline = task.deadline ?? store.today
    rhythm = store.data.habits.first { $0.taskID == task.id }?.rhythm
    lastDone = store.habitDays(task.id).last
    (oldRhythm, oldLastDone) = (rhythm, lastDone)
    (notes, tags, important) = (task.notes, task.tags, task.important)
  }

  /// Subtasks and tasks from Apple Reminders cannot repeat.
  func canRepeat(in store: Store) -> Bool {
    store.task(taskID).map(store.canRepeat) ?? true
  }
  /// How the habit is going with what was changed here.
  func habit(_ rhythm: Rhythm, in store: Store) -> HabitState {
    let today = Day(store.today, in: store.calendar)
    var days = taskID.map(store.habitDays) ?? []
    if lastDone != oldLastDone {
      days.removeAll { $0 == oldLastDone || $0 == lastDone }
      if let lastDone { days.append(lastDone) }
      days.sort()
    }
    let since = store.data.habits.first { $0.taskID == taskID && $0.rhythm == rhythm }?.since
    return HabitState(rhythm, since: since ?? today, days: days, today: today)
  }

  /// A new task with notes but no title gets a neutral one, so the notes are never thrown away.
  var name: String {
    let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty && original == nil ? WorkItem.fallbackTitle(notes: notes) : name
  }
  var end: Date { start.adding(minutes: length) }
  var validEstimate: Int? { Int(estimate).flatMap { (1...525_600).contains($0) ? $0 : nil } }

  /// Sets the end by time of day. An end before the start means the next day.
  mutating func setEnd(_ date: Date, calendar: Calendar) {
    let time = calendar.dateComponents([.hour, .minute], from: date)
    // Not a difference of two times of day, which is wrong when the clocks change in between.
    guard let end = calendar.nextDate(after: start, matching: time, matchingPolicy: .nextTime)
    else { return }
    length = max(1, Int((end.timeIntervalSince(start) / 60).rounded(.up)))
  }

  @discardableResult func save(in store: Store, as action: String? = nil) -> WorkItem? {
    store.undoable(action ?? (taskID == nil ? "New Task" : "Edit")) { write(to: store) }
  }
  private func write(to store: Store) -> WorkItem? {
    guard let original else {
      guard !name.isEmpty else { return nil }
      let place = store.openPlace(projectID, groupID)
      let parent = store.task(parentID).flatMap { store.data.archive.contains($0) ? nil : $0.id }
      let item = store.addTask(
        // It may have been time for a whole project, but a task is always in one of its groups.
        name, projectID: place.project,
        groupID: place.group ?? store.project(place.project)?.mainGroup?.id, parentID: parent,
        estimate: validEstimate ?? length)
      store.update(item.id) { $0 = applied(to: $0, in: store) }
      saveHabit(item.id, in: store)
      return store.task(item.id)
    }
    // A task deleted while its popover was open must not come back.
    guard let current = store.task(original.id) else { return nil }
    if original.projectID != projectID || original.groupID != groupID {
      // If its new place is archived by now, the task stays where it is.
      if !store.data.archive.contains(projectID, groupID) {
        store.assign(current, projectID: projectID, groupID: groupID)
      }
    }
    // Only what was edited here. The task may have been synced or scheduled in the meantime.
    let old = TaskDraft(original, store: store).applied(to: original, in: store)
    let new = applied(to: original, in: store)
    if old != new { store.update(original.id) { $0.apply(from: old, to: new) } }
    saveHabit(original.id, in: store)
    return store.task(original.id)
  }
  private func saveHabit(_ id: UUID, in store: Store) {
    if rhythm != oldRhythm { store.setRhythm(id, rhythm) }
    if lastDone != oldLastDone { store.moveHabitEntry(id, from: oldLastDone, to: lastDone) }
  }
  private func applied(to item: WorkItem, in store: Store) -> WorkItem {
    var item = item
    if !name.isEmpty { item.title = name }
    item.estimate = validEstimate ?? item.estimate
    item.start = scheduled ? start : nil
    item.duration = scheduled && length != item.estimate ? length : nil
    // The rhythm says when a habit is due.
    let repeats = rhythm != nil && canRepeat(in: store)
    item.deadline = due && !repeats ? store.day(0, from: deadline) : nil
    if notes != item.notes { item.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines) }
    item.tags = store.known(tags + Tag.split(newTag))
    item.important = important
    return item
  }
}

extension WorkItem {
  /// Says nothing about the notes, as AI apps can see titles but not always notes. Empty if there
  /// are none, as then nothing would be lost.
  static func fallbackTitle(notes: String) -> String {
    notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : "Untitled task"
  }
}

extension Store {
  /// The next quarter hour, a friendly default when a task gets a time.
  var nextSlot: Date {
    Date(timeIntervalSinceReferenceDate: ceil(clock.read().timeIntervalSinceReferenceDate / 900) * 900)
  }
}
