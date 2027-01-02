import SwiftUI

/// Undo for changes to tasks and tracked time. Each step stores only what it touched, so undoing
/// never rolls back the timer, time logged since or anything synced from Apple in the meantime.
struct UndoHistory {
  struct Slot {
    let id: UUID
    let index: Int
    /// Nil when the task did not exist.
    let item: WorkItem?
  }
  /// What a step replaced, and with what.
  struct Change<Value> {
    var old: Value
    var new: Value
    var reversed: Self { .init(old: new, new: old) }
  }
  struct Step {
    /// Tells whether it is still the last one.
    let id = UUID()
    let name: String
    var tasks = Change<[Slot]>(old: [], new: [])
    /// Time blocks that changed. Their order means nothing.
    var blocks = Change<[TimeBlock]>(old: [], new: [])
    var habits = Change<[Habit]>(old: [], new: [])
    var entries = Change<[HabitEntry]>(old: [], new: [])
    /// When projects and groups were archived, only those that changed.
    var archive = Change<[UUID: Date]>(old: [:], new: [:])
    var time = Change<[Entry]>(old: [], new: [])
    var deletedNote: (Note, Int)?
    /// A change in Apple Calendar. Such a step has nothing else.
    var event: EventChange?
    /// Time, note deletions and calendar edits each have their own steps.
    var isTime: Bool { !time.old.isEmpty || !time.new.isEmpty }
    /// The habit this step checked off. Editing its last day adds an entry as well.
    var checkedOff: UUID? { name == Self.complete ? entries.new.first?.taskID : nil }
    static let complete = "Complete"
    /// Everything it could tick off or reopen.
    var taskIDs: Set<UUID> {
      Set((tasks.old + tasks.new).map(\.id)).union((entries.old + entries.new).map(\.taskID))
    }
  }
  var undo: [Step] = []
  var redo: [Step] = []
  /// Nested changes belong to the outermost action.
  var recording = false

  /// These reminders are open again for the next time. Completing the last time must not be
  /// repeated on the next one.
  mutating func forgetCompletion(of ids: Set<UUID>) {
    guard !ids.isEmpty else { return }
    func open(_ slot: Slot) -> Slot {
      guard ids.contains(slot.id), var item = slot.item else { return slot }
      item.setDone(false)
      return Slot(id: slot.id, index: slot.index, item: item)
    }
    func open(_ step: Step) -> Step? {
      guard step.tasks.old.contains(where: { ids.contains($0.id) }) else { return step }
      // Nothing is left of a step that only completed it.
      if step.name == Step.complete, ids.isSuperset(of: step.tasks.old.map(\.id)) { return nil }
      var copy = step
      copy.tasks = Change(old: step.tasks.old.map(open), new: step.tasks.new.map(open))
      return copy
    }
    undo = undo.compactMap(open)
    redo = redo.compactMap(open)
  }
  mutating func forgetTime(_ ids: Set<UUID>) {
    guard !ids.isEmpty else { return }
    func isGone(_ step: Step) -> Bool {
      (step.time.old + step.time.new).contains { ids.contains($0.id) }
    }
    undo.removeAll(where: isGone)
    redo.removeAll(where: isGone)
  }
}

extension Store {
  var canUndo: Bool { !history.undo.isEmpty }
  var canRedo: Bool { !history.redo.isEmpty }
  var undoTitle: String { history.undo.last.map { "Undo " + $0.name } ?? "Undo" }
  var redoTitle: String { history.redo.last.map { "Redo " + $0.name } ?? "Redo" }

  /// Runs a change and remembers how to reverse it.
  @discardableResult func undoable<T>(_ name: String, _ change: () -> T) -> T {
    guard !history.recording else { return change() }
    history.recording = true
    let old = withoutDraft(data)
    let result = savingTogether(change)
    history.recording = false
    let new = withoutDraft(data)
    func slots(_ tasks: [WorkItem]) -> [UUID: UndoHistory.Slot] {
      Dictionary(
        firstWins: tasks.enumerated().map {
          ($0.element.id, .init(id: $0.element.id, index: $0.offset, item: $0.element))
        })
    }
    let (from, to) = (slots(old.tasks), slots(new.tasks))
    let changed = Set(from.keys).union(to.keys).filter { from[$0]?.item != to[$0]?.item }
    let (oldArchive, archive) = (old.archiveDates, new.archiveDates)
    guard
      !changed.isEmpty || old.blocks != new.blocks || old.habits != new.habits
        || old.habitLog != new.habitLog || oldArchive != archive
    else { return result }
    let none = { UndoHistory.Slot(id: $0, index: 0, item: nil) }
    record(
      .init(
        name: name,
        tasks: .init(
          old: changed.map { from[$0] ?? none($0) }, new: changed.map { to[$0] ?? none($0) }),
        blocks: Self.difference(old.blocks, new.blocks),
        habits: Self.difference(old.habits, new.habits),
        entries: Self.difference(old.habitLog, new.habitLog),
        archive: .init(
          old: oldArchive.filter { archive[$0.key] != $0.value },
          new: archive.filter { oldArchive[$0.key] != $0.value })))
    return result
  }
  func record(_ step: UndoHistory.Step) {
    history.undo.append(step)
    if history.undo.count > 100 { history.undo.removeFirst() }
    history.redo = []
  }
  /// Asks first when later times of a repeating event would go, unless `agreed`.
  func undo(agreed: Bool = false) {
    finishDetails()
    if !agreed, let change = history.undo.last?.event, change.endsSeriesOnUndo {
      seriesUndo = change
      return
    }
    step(from: \.undo, to: \.redo, undoing: true)
  }
  func redo() {
    finishDetails()
    step(from: \.redo, to: \.undo, undoing: false)
  }
  /// Takes the last step of one list back, or makes it again, and moves it to the other list.
  private func step(
    from: WritableKeyPath<UndoHistory, [UndoHistory.Step]>,
    to: WritableKeyPath<UndoHistory, [UndoHistory.Step]>, undoing: Bool
  ) {
    guard var step = history[keyPath: from].popLast() else { return }
    if let (note, index) = step.deletedNote {
      // A note brought back or edited elsewhere wins, even on the next redo.
      if undoing {
        guard !data.notes.contains(where: { $0.id == note.id }),
          note.projectID == nil || project(note.projectID) != nil
        else { return }
        data.notes.insert(note, at: min(index, data.notes.count))
      } else {
        guard let i = data.notes.firstIndex(of: note) else { return }
        data.notes.remove(at: i)
      }
      history[keyPath: to].append(step)
      return
    }
    if let event = step.event {
      switch swap(event, undoing: undoing) {
      case .done(let now):
        step.event = now
        history[keyPath: to].append(step)
      case .failed: history[keyPath: from].append(step)
      case .impossible: break
      }
      return
    }
    func directed<T>(_ change: UndoHistory.Change<T>) -> UndoHistory.Change<T> {
      undoing ? change.reversed : change
    }
    if step.isTime {
      let time = directed(step.time)
      if replaceTime(time.old, with: time.new) { history[keyPath: to].append(step) }
      return
    }
    followingTicks(of: step.taskIDs) {
      restore(directed(step.archive))
      let tasks = directed(step.tasks)
      restore(tasks)
      restore(directed(step.blocks))
      let kept = kept(tasks.new)
      restore(\.habits, directed(step.habits), except: kept)
      restore(\.habitLog, directed(step.entries), except: kept)
      // The step can archive the task in focus, or move it back to where it is archived by now.
      endSession(in: data.archive)
    }
    forgetCompleted()
    history[keyPath: to].append(step)
  }

  /// The timer ends when its task is ticked off again, and comes back when the task is reopened.
  private func followingTicks(of ids: Set<UUID>, _ change: () -> Void) {
    func ticked() -> Set<UUID> { ids.filter { task($0).map(self.ticked) == true } }
    let (before, focused) = (ticked(), current?.id)
    savingTogether {
      change()
      let after = ticked()
      for id in after.subtracting(before) {
        if id != focused { finishedTimers[id] = nil } else if current?.id == id { finishSession() }
      }
      reopenTimers(before.subtracting(after))
    }
  }
  /// Nothing says "Completed" any longer about a task that is open again.
  func forgetCompleted() {
    if let last = lastCompleted, task(last.id).map(ticked) != true { lastCompleted = nil }
  }
  private static func difference<T: Hashable>(_ old: [T], _ new: [T]) -> UndoHistory.Change<[T]> {
    // Most changes only touch tasks, and there can be years of entries.
    guard old != new else { return .init(old: [], new: []) }
    return .init(old: Array(Set(old).subtracting(new)), new: Array(Set(new).subtracting(old)))
  }
  /// Tasks this step would have removed, but which were edited elsewhere since.
  private func kept(_ target: [UndoHistory.Slot]) -> Set<UUID> {
    Set(target.filter { $0.item == nil && task($0.id) != nil }.map(\.id))
  }
  private func restore<T: HabitPart>(
    _ list: WritableKeyPath<Journal, [T]>, _ change: UndoHistory.Change<[T]>,
    except kept: Set<UUID>
  ) {
    let target = change.new
    let replaced = change.old.filter { !kept.contains($0.taskID) }
    guard !target.isEmpty || !replaced.isEmpty else { return }
    func byID(_ items: [T]) -> [UUID: T] {
      Dictionary(firstWins: items.map { ($0.id, $0) })
    }
    let (expected, now) = (byID(replaced), byID(data[keyPath: list]))
    // Changed elsewhere since, which wins over bringing back an older edit.
    let ids = Set((target + replaced).map(\.id)).filter { now[$0] == expected[$0] }
    data[keyPath: list] =
      data[keyPath: list].filter { !ids.contains($0.id) }
      + target.filter { ids.contains($0.id) && task($0.taskID) != nil }
  }
  private func restore(_ change: UndoHistory.Change<[UUID: Date]>) {
    let (target, replaced) = (change.new, change.old)
    guard !target.isEmpty || !replaced.isEmpty else { return }
    let now = data.archiveDates
    // Changed elsewhere since, which wins over an older edit.
    for id in Set(target.keys).union(replaced.keys) where now[id] == replaced[id] {
      data.setArchived(id, target[id])
    }
  }
  private func restore(_ change: UndoHistory.Change<[TimeBlock]>) {
    let (target, replaced) = (change.new, change.old)
    guard !target.isEmpty || !replaced.isEmpty else { return }
    func byID(_ blocks: [TimeBlock]) -> [UUID: TimeBlock] {
      Dictionary(firstWins: blocks.map { ($0.id, $0) })
    }
    func hasGroup(_ block: TimeBlock) -> Bool {
      guard let owner = project(block.projectID) else { return false }
      return block.groupID.map { id in owner.groups.contains { $0.id == id } } ?? true
    }
    let (old, edited) = (byID(target), byID(replaced))
    let present = Set(data.blocks.map(\.id))
    // Changed, deleted or brought back elsewhere since, which wins over an older edit.
    var blocks = data.blocks.compactMap { now -> TimeBlock? in
      guard let edited = edited[now.id] else { return now }
      let sameTime = (now.start, now.duration) == (edited.start, edited.duration)
      // A deleted group was replaced by the first one, which is no edit of this block.
      let samePlace =
        now.projectID == edited.projectID
        && (now.groupID == edited.groupID
          || !hasGroup(edited) && now.groupID == project(now.projectID)?.mainGroup?.id)
      guard let old = old[now.id] else { return sameTime && samePlace ? nil : now }
      var block = now
      if sameTime { (block.start, block.duration) = (old.start, old.duration) }
      if samePlace, (old.projectID, old.groupID) != (edited.projectID, edited.groupID),
        project(old.projectID) != nil
      {
        (block.projectID, block.groupID) = (old.projectID, old.groupID)
      }
      return block
    }
    blocks += target.filter {
      edited[$0.id] == nil && !present.contains($0.id) && project($0.projectID) != nil
    }
    for i in blocks.indices where old[blocks[i].id] != nil && !hasGroup(blocks[i]) {
      blocks[i].groupID = project(blocks[i].projectID)?.mainGroup?.id
    }
    data.blocks = blocks
  }
  /// Leaves out what changes without an edit, such as the group when it is deleted.
  private func isEdited(_ now: WorkItem, since made: WorkItem) -> Bool {
    let isSynced = isSyncedReminder(now)
    return (now.projectID, now.parentID, now.done) != (made.projectID, made.parentID, made.done)
      || (now.estimate, now.start, now.duration) != (made.estimate, made.start, made.duration)
      || (now.notes, now.tags, now.important) != (made.notes, made.tags, made.important)
      || !isSynced && (now.title, now.deadline) != (made.title, made.deadline)
  }
  private func restore(_ change: UndoHistory.Change<[UndoHistory.Slot]>) {
    let (target, replaced) = (change.new, change.old)
    let edited = Dictionary(firstWins: replaced.map { ($0.id, $0.item) })
    // Bring back only what the action changed, unless it was synced or edited again since.
    let slots = target.compactMap { slot -> UndoHistory.Slot? in
      guard var item = slot.item, let after = edited[slot.id] ?? nil else {
        guard let now = task(slot.id) else { return slot }
        // Created by this step: it only goes away as it was. Deleted by it: it is back already.
        guard let made = edited[slot.id] ?? nil else { return nil }
        return isEdited(now, since: made) ? nil : slot
      }
      // Deleted elsewhere since, which wins over bringing back an older edit.
      guard var now = task(slot.id) else { return nil }
      // The edit may predate syncing this list.
      if isSyncedReminder(now) {
        item.title = now.title
        item.deadline = now.deadline
      }
      let owner = project(after.projectID)
      let isReplaced =
        owner?.groups.contains { $0.id == after.groupID } != true
        && now.groupID == owner?.mainGroup?.id
      now.revert(from: after, to: item, groupFollows: after.parentID != nil || isReplaced)
      return .init(id: slot.id, index: slot.index, item: now)
    }
    // End the timer properly if its task disappears or is completed again.
    if let current, let slot = slots.first(where: { $0.id == current.id }),
      slot.item == nil || slot.item?.done == true
    {
      finishSession()
    }
    let ids = Set(slots.map(\.id))
    let old = Dictionary(firstWins: data.tasks.filter { ids.contains($0.id) }.map { ($0.id, $0) })
    var copy = data
    // Steps count positions without a draft, so it steps aside and returns to the row it was below.
    let place = copy.tasks.firstIndex { $0.id == draftID }
    let above = place.flatMap { $0 > 0 ? copy.tasks[$0 - 1].id : nil }
    let draft = place.map { copy.tasks.remove(at: $0) }
    copy.tasks.removeAll { ids.contains($0.id) }
    for slot in slots.sorted(by: { $0.index < $1.index }) {
      guard var item = slot.item else {
        if let reminder = old[slot.id]?.reminderID { copy.hiddenReminders.insert(reminder) }
        continue
      }
      // The group can be gone by now. Keep the task visible in the first one.
      if let owner = project(item.projectID),
        !owner.groups.contains(where: { $0.id == item.groupID })
      {
        item.groupID = owner.mainGroup?.id
      }
      if let reminder = item.reminderID { copy.hiddenReminders.remove(reminder) }
      copy.tasks.insert(item, at: min(slot.index, copy.tasks.count))
    }
    if let draft, let place {
      let i = above.flatMap { id in copy.tasks.firstIndex { $0.id == id } }.map { $0 + 1 }
      copy.tasks.insert(draft, at: i ?? min(place, copy.tasks.count))
    }
    // A parent can disappear with this step, or have gone away since it was recorded.
    // Check after all insertions, since a child can come before its parent.
    let present = Set(copy.tasks.map(\.id))
    for i in copy.tasks.indices {
      guard let parent = copy.tasks[i].parentID, !present.contains(parent) else { continue }
      if ids.contains(parent) || ids.contains(copy.tasks[i].id) { copy.tasks[i].parentID = nil }
    }
    // Moved into each other elsewhere since: this step leaves the task where it is now.
    var parents = Dictionary(firstWins: copy.tasks.map { ($0.id, $0.parentID) })
    func isBelowItself(_ id: UUID) -> Bool {
      var seen: Set<UUID> = []
      var above = parents[id] ?? nil
      while let parent = above, seen.insert(parent).inserted {
        if parent == id { return true }
        above = parents[parent] ?? nil
      }
      return false
    }
    for i in copy.tasks.indices {
      let id = copy.tasks[i].id
      guard ids.contains(id), isBelowItself(id) else { continue }
      if let was = old[id] {
        (copy.tasks[i].projectID, copy.tasks[i].groupID) = (was.projectID, was.groupID)
        copy.tasks[i].parentID = was.parentID.flatMap { present.contains($0) ? $0 : nil }
        parents[id] = copy.tasks[i].parentID
      }
      if isBelowItself(id) {
        copy.tasks[i].parentID = nil
        parents[id] = .some(nil)
      }
    }
    copy.placeSubtasks()
    copy.forgetFinishedCountdowns()
    data = copy
    celebration = nil
    for slot in slots {
      guard let item = slot.item, let was = old[item.id], was.done != item.done else { continue }
      syncCompletion(item)
    }
  }
}

#if os(macOS)
  /// Edit menu entries. Text fields keep their own undo while they are being edited.
  struct UndoCommands: Commands {
    let store: Store
    var body: some Commands {
      CommandGroup(replacing: .undoRedo) {
        UndoButtons(store: store)
      }
    }
  }
  /// A view of its own, so the menu follows the history as it changes.
  private struct UndoButtons: View {
    let store: Store
    var body: some View {
      Button(store.undoTitle) {
        if !Self.sendToText("undo:", available: \.canUndo) { store.undo() }
      }.keyboardShortcut("z")
      Button(store.redoTitle) {
        if !Self.sendToText("redo:", available: \.canRedo) { store.redo() }
      }.keyboardShortcut("z", modifiers: [.command, .shift])
    }
    /// True when a text field or an open popover should handle the shortcut instead of the calendar.
    private static func sendToText(_ action: String, available: KeyPath<UndoManager, Bool>) -> Bool
    {
      guard let window = NSApp.keyWindow else { return false }
      if let text = window.firstResponder as? NSTextView,
        let manager = text.undoManager, manager[keyPath: available]
      {
        return NSApp.sendAction(Selector(action), to: nil, from: nil)
      }
      return window.parent != nil || window.sheetParent != nil
    }
  }
#endif
