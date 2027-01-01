import Foundation

extension Store {
  /// The parent of a task, the parent of that one, and so on. Ends where tasks are each other's
  /// parents, which edits on two devices can lead to.
  func parents(of task: WorkItem) -> [WorkItem] {
    var result: [WorkItem] = []
    var seen: Set<UUID> = [task.id]
    var next = self.task(task.parentID)
    while let parent = next, seen.insert(parent.id).inserted {
      result.append(parent)
      next = self.task(parent.parentID)
    }
    return result
  }
  /// The subtasks of a task at any depth.
  func descendants(of id: UUID) -> [WorkItem] {
    var result: [WorkItem] = []
    var seen: Set<UUID> = [id]
    var queue = [id]
    while let next = queue.popLast() {
      for child in children(next) where seen.insert(child.id).inserted {
        queue.append(child.id)
        result.append(child)
      }
    }
    return result
  }
  func toggleDone(_ item: WorkItem) {
    guard let item = task(item.id) else { return }
    tick()
    if data.left[item.id] != nil { data.left[item.id] = nil }
    let wasFocused = current?.id == item.id
    if wasFocused {
      finishSession()
      lastCompleted = item
    } else if !ticked(item) {
      // What is left from an earlier time says nothing about this one.
      finishedTimers[item.id] = nil
    }
    if let habit = habit(item) {
      // Finishing another round on the same day never takes the first one back.
      if habit.doneToday, !wasFocused {
        uncheck(item)
        reopenTimers([item.id])
      } else {
        checkOff(item)
      }
      settleAlarm()
      return
    }
    undoable(item.done ? "Reopen" : "Complete") {
      update(item.id) {
        $0.setDone(!$0.done, at: now)
        $0.touched = now
      }
    }
    if let changed = task(item.id) {
      if changed.done {
        let finished = celebration(for: changed)
        if let finished { celebration = finished }
        onComplete(changed, finished)
      } else {
        celebration = nil
        reopenTimers([changed.id])
        forgetCompleted()
      }
      syncCompletion(changed)
    }
    settleAlarm()
  }
  func update(_ id: UUID, _ change: (inout WorkItem) -> Void) {
    guard let i = data.tasks.firstIndex(where: { $0.id == id }) else { return }
    let current = data.tasks[i]
    var copy = current
    change(&copy)
    // A list may have been turned on while a title or draft was being edited.
    if isSyncedReminder(current) {
      copy.title = current.title
      copy.deadline = current.deadline
      if copy == current { return }
    }
    copy.touched = clock.read()
    data.tasks[i] = copy
  }
  @discardableResult func addTask(
    _ title: String, projectID: UUID? = nil, groupID: UUID? = nil, parentID: UUID? = nil,
    estimate: Int = 30, start: Date? = nil, deadline: Date? = nil
  ) -> WorkItem {
    let parent = task(parentID)
    let pid = parent?.projectID ?? projectID
    let item = WorkItem(
      title: title, projectID: pid,
      groupID: parent?.groupID ?? groupID ?? project(pid)?.mainGroup?.id, parentID: parentID,
      estimate: max(1, estimate), start: start, deadline: deadline, touched: clock.read())
    data.tasks.append(item)
    return item
  }
  /// Moves a task with its subtasks to another project or group. It becomes a top-level task there.
  func assign(_ item: WorkItem, projectID: UUID?, groupID: UUID?) {
    let ids = Set([item.id] + descendants(of: item.id).map(\.id))
    let group = groupID ?? project(projectID)?.mainGroup?.id
    var copy = data
    for i in copy.tasks.indices where ids.contains(copy.tasks[i].id) {
      copy.tasks[i].projectID = projectID
      copy.tasks[i].groupID = group
      if copy.tasks[i].id == item.id { copy.tasks[i].parentID = nil }
    }
    data = copy
  }
  func delete(_ item: WorkItem) {
    finishDetails()
    let ids = Set([item.id] + descendants(of: item.id).map(\.id))
    if let current, ids.contains(current.id) {
      checkpoint()
      data.session = nil
    }
    undoable("Delete") {
      if let draftID, ids.contains(draftID) { self.draftID = nil }
      data.remove(ids)
    }
  }
  func indent(_ item: WorkItem) {
    guard let t = task(item.id),
      let previous = data.tasks.prefix(while: { $0.id != t.id }).last(where: {
        $0.groupID == t.groupID && $0.parentID == t.parentID && $0.projectID == t.projectID
          && settled($0) == settled(t)
      })
    else { return }
    // Among the subtasks it comes last, where it was on screen.
    undoable("Indent") { place(t.id, at: DropMark(item: .task(previous.id), edge: nil)) }
  }
  func outdent(_ item: WorkItem) {
    guard let parent = task(task(item.id)?.parentID),
      let i = data.tasks.firstIndex(where: { $0.id == item.id })
    else { return }
    var tasks = data.tasks
    var t = tasks.remove(at: i)
    t.parentID = parent.parentID
    t.touched = clock.read()
    tasks.insert(t, at: tasks.firstIndex { $0.id == parent.id }! + 1)
    undoable("Outdent") { data.tasks = tasks }
  }
  @discardableResult func addProject(_ name: String, color: Hue, deadline: Date? = nil) -> Project {
    let project = Project(
      name: name.trimmingCharacters(in: .whitespacesAndNewlines), color: color, deadline: deadline)
    data.projects.append(project)
    return project
  }
  /// Removes the project with its tasks and notes. A running session on it is ended first.
  func deleteProject(_ id: UUID) {
    // Restored later, its tasks have what was typed last.
    finishEditing()
    let isCurrent = current?.projectID == id
    if isCurrent { checkpoint() }
    // What could not be saved could not be restored either, so then the project stays.
    guard save() else { return }
    if isCurrent { data.session = nil }
    if let last = lastCompleted, last.projectID == id { lastCompleted = nil }
    // Its tasks cannot come back without it.
    history = UndoHistory()
    var copy = data
    let gone = Set(copy.tasks.filter { $0.projectID == id }.map(\.id))
    copy.remove(gone)
    copy.projects.removeAll { $0.id == id }
    copy.log.removeAll { gone.contains($0.taskID) }
    copy.notes.removeAll { $0.projectID == id }
    copy.blocks.removeAll { $0.projectID == id }
    if screen == .project(id) { screen = .overview }
    data = copy
  }
  func addNote(_ text: String, projectID: UUID? = nil) {
    data.notes.append(Note(text: text, projectID: projectID))
  }
  func editNote(_ note: Note, _ text: String) {
    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty, clean != note.text,
      let i = data.notes.firstIndex(where: { $0.id == note.id })
    else { return }
    data.notes[i].text = clean
  }
  func deleteNote(_ note: Note) {
    guard let index = data.notes.firstIndex(where: { $0.id == note.id }) else { return }
    let removed = data.notes.remove(at: index)
    record(.init(name: "Delete Note", deletedNote: (removed, index)))
  }
  /// Adds an open copy with its subtasks right below. Plans, logged time, the rhythm and the link to
  /// Apple Reminders stay with the original.
  @discardableResult func duplicate(_ item: WorkItem) -> WorkItem? {
    guard let now = task(item.id), !data.archive.contains(now),
      let i = data.tasks.firstIndex(where: { $0.id == item.id })
    else { return nil }
    var copies: [WorkItem] = []
    var seen: Set<UUID> = []
    func copy(_ task: WorkItem, below parent: UUID?) {
      guard task.id != draftID, seen.insert(task.id).inserted else { return }
      var new = task
      new.id = UUID()
      new.parentID = parent
      new.setDone(false)
      (new.start, new.duration, new.reminderID, new.listID) = (nil, nil, nil, nil)
      new.touched = clock.read()
      copies.append(new)
      for child in children(task.id) { copy(child, below: new.id) }
    }
    copy(data.tasks[i], below: data.tasks[i].parentID)
    guard !copies.isEmpty else { return nil }
    undoable("Duplicate") { data.tasks.insert(contentsOf: copies, at: i + 1) }
    return task(copies[0].id)
  }
}
