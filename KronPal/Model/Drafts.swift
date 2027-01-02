import Foundation

/// The lines of text a task has.
enum TaskLine { case title, notes, tags }

/// The task that is being typed right in its row.
struct InlineEdit: Equatable {
  /// The task as it was when editing began.
  let original: WorkItem
  var title: String
  var notes: String
  var tags: [String]
  /// A tag that is still being typed.
  var newTag = ""
  /// Where the cursor is.
  var line = TaskLine.title
  /// What the open editor for time, deadline and rhythm has changed so far.
  var draft: TaskDraft?
  /// Where the cursor goes when the field appears again elsewhere, for example after indenting.
  var caret: NSRange?

  init(_ task: WorkItem) {
    original = task
    (title, notes, tags) = (task.title, task.notes, task.tags)
  }
  var id: UUID { original.id }
  var name: String {
    title.components(separatedBy: .newlines).joined(separator: " ")
      .trimmingCharacters(in: .whitespaces)
  }
}

extension Store {
  /// Adds an untitled task to type into. Until it is finished it is neither saved nor undoable.
  /// Without a project it goes to the inbox, where a mark is only needed for subtasks.
  func beginDraft(in project: UUID?, at mark: DropMark? = nil) -> UUID {
    finishDraft("")
    return quietly {
      let item = WorkItem(
        title: "", projectID: project, groupID: self.project(project)?.mainGroup?.id,
        touched: clock.read())
      draftID = item.id
      data.tasks.append(item)
      if let mark { place(item.id, at: mark) }
      return item.id
    }
  }
  /// Neither a save nor an undo step can rely on a draft still being there later.
  func withoutDraft(_ all: [WorkItem]) -> [WorkItem] {
    guard let id = draftID else { return all }
    var tasks = all.filter { $0.parentID != id }
    guard let i = tasks.firstIndex(where: { $0.id == id }) else { return all }
    // Its children take its place, even if a move put them at the end of the list.
    var lifted = all.filter { $0.parentID == id }
    let parent = tasks[i].parentID.flatMap { parent in all.first { $0.id == parent }?.id }
    for j in lifted.indices { lifted[j].parentID = parent }
    tasks.replaceSubrange(i...i, with: lifted)
    return tasks
  }
  func withoutDraft(_ journal: Journal) -> Journal {
    guard let id = draftID else { return journal }
    var copy = journal
    copy.tasks = withoutDraft(journal.tasks)
    copy.habits.removeAll { $0.taskID == id }
    copy.habitLog.removeAll { $0.taskID == id }
    return copy
  }
  /// Keeps the new task under this name, as one step to undo. Without a name it disappears.
  @discardableResult func finishDraft(_ title: String) -> Bool {
    guard let id = draftID else { return false }
    // Its title can be erased after notes were written.
    let title = title.isEmpty ? WorkItem.fallbackTitle(notes: task(id)?.notes ?? "") : title
    guard !title.isEmpty, let i = data.tasks.firstIndex(where: { $0.id == id }) else {
      let rest = withoutDraft(data)
      draftID = nil
      data = rest
      return false
    }
    var item = data.tasks[i]
    item.title = title
    // Undo may have removed the task it was indented under.
    if let parent = item.parentID, task(parent) == nil { item.parentID = nil }
    undoable("New Task") {
      draftID = nil
      data.tasks[i] = item
      if data.archive.contains(item) {
        let place = openPlace(item.projectID, item.groupID)
        assign(item, projectID: place.project, groupID: place.group)
      }
    }
    return true
  }
  /// Changes to a task that is still being typed belong to its creation.
  func change<T>(_ id: UUID, _ action: () -> T) -> T {
    id == draftID ? quietly(action) : action()
  }
  private func quietly<T>(_ action: () -> T) -> T {
    let recording = history.recording
    history.recording = true
    defer { history.recording = recording }
    return action()
  }
  /// Saves what was typed about a task, as one step to undo.
  func save(_ edit: InlineEdit) {
    var new = edit.original
    // Only if it was typed, as a new line in the old title would look like a change.
    if edit.title != new.title, !edit.name.isEmpty { new.title = edit.name }
    if edit.notes != new.notes {
      new.notes = edit.notes.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let tags = edit.tags + Tag.split(edit.newTag)
    if tags != new.tags { new.tags = known(tags) }
    guard new != edit.original else { return }
    var renamed = edit.original
    renamed.title = new.title
    change(edit.id) {
      undoable(new == renamed ? "Rename" : "Edit") {
        update(edit.id) { $0.apply(from: edit.original, to: new) }
      }
    }
  }
}
