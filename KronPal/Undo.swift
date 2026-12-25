import SwiftUI

/// Undo for task changes. Each step stores only the tasks it touched, so undoing never rolls back
/// the timer, logged time or anything synced from Apple in the meantime.
struct UndoHistory {
  struct Slot {
    let id: UUID
    let index: Int
    /// Nil when the task did not exist.
    let item: WorkItem?
  }
  struct Step {
    let name: String
    let before: [Slot]
    let after: [Slot]
    /// Time blocks that changed. Their order means nothing.
    var oldBlocks: [TimeBlock] = []
    var newBlocks: [TimeBlock] = []
    var oldHabits: [Habit] = []
    var newHabits: [Habit] = []
    var oldEntries: [HabitEntry] = []
    var newEntries: [HabitEntry] = []
    /// The habit this step checked off. Editing its last day adds an entry as well.
    var checkedOff: UUID? { name == Self.complete ? newEntries.first?.taskID : nil }
    static let complete = "Complete"
  }
  var undo: [Step] = []
  var redo: [Step] = []
  /// Nested changes belong to the outermost action.
  var recording = false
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
    let before = withoutDraft(data)
    let (old, oldBlocks) = (before.tasks, before.blocks)
    let (oldHabits, oldEntries) = (before.habits, before.habitLog)
    let result = change()
    history.recording = false
    let after = withoutDraft(data)
    let (new, blocks, habits, entries) = (after.tasks, after.blocks, after.habits, after.habitLog)
    func map(_ tasks: [WorkItem]) -> [UUID: UndoHistory.Slot] {
      Dictionary(
        tasks.enumerated().map {
          ($0.element.id, .init(id: $0.element.id, index: $0.offset, item: $0.element))
        }, uniquingKeysWith: { first, _ in first })
    }
    let (from, to) = (map(old), map(new))
    let changed = Set(from.keys).union(to.keys).filter { from[$0]?.item != to[$0]?.item }
    guard
      !changed.isEmpty || oldBlocks != blocks || oldHabits != habits || oldEntries != entries
    else { return result }
    let none = { UndoHistory.Slot(id: $0, index: 0, item: nil) }
    history.undo.append(
      .init(
        name: name, before: changed.map { from[$0] ?? none($0) },
        after: changed.map { to[$0] ?? none($0) },
        oldBlocks: oldBlocks.filter { !blocks.contains($0) },
        newBlocks: blocks.filter { !oldBlocks.contains($0) },
        oldHabits: Self.missing(oldHabits, in: habits),
        newHabits: Self.missing(habits, in: oldHabits),
        oldEntries: Self.missing(oldEntries, in: entries),
        newEntries: Self.missing(entries, in: oldEntries)))
    if history.undo.count > 100 { history.undo.removeFirst() }
    history.redo = []
    return result
  }
  func undo() {
    guard let step = history.undo.popLast() else { return }
    restore(step.before, from: step.after)
    restore(step.oldBlocks, from: step.newBlocks)
    restore(\.habits, step.oldHabits, from: step.newHabits)
    restore(\.habitLog, step.oldEntries, from: step.newEntries)
    forgetCompleted()
    history.redo.append(step)
  }
  func redo() {
    guard let step = history.redo.popLast() else { return }
    if let current, step.checkedOff == current.id {
      checkpoint()
      data.session = nil
    }
    restore(step.after, from: step.before)
    restore(step.newBlocks, from: step.oldBlocks)
    restore(\.habits, step.newHabits, from: step.oldHabits)
    restore(\.habitLog, step.newEntries, from: step.oldEntries)
    forgetCompleted()
    history.undo.append(step)
  }

  /// Nothing says "Completed" any longer about a task that is open again.
  func forgetCompleted() {
    if let last = lastCompleted, task(last.id).map(ticked) != true { lastCompleted = nil }
  }
  private static func missing<T: Hashable>(_ all: [T], in others: [T]) -> [T] {
    // Most changes have nothing to do with habits, and there can be years of entries.
    all == others ? [] : Array(Set(all).subtracting(others))
  }
  private func restore<T: HabitPart>(
    _ list: WritableKeyPath<Journal, [T]>, _ target: [T], from replaced: [T]
  ) {
    guard !target.isEmpty || !replaced.isEmpty else { return }
    func byID(_ items: [T]) -> [UUID: T] {
      Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
    let (expected, now) = (byID(replaced), byID(data[keyPath: list]))
    // Changed elsewhere since, which wins over bringing back an older edit.
    let ids = Set((target + replaced).map(\.id)).filter { now[$0] == expected[$0] }
    data[keyPath: list] =
      data[keyPath: list].filter { !ids.contains($0.id) }
      + target.filter { ids.contains($0.id) && task($0.taskID) != nil }
  }
  private func restore(_ target: [TimeBlock], from replaced: [TimeBlock]) {
    guard !target.isEmpty || !replaced.isEmpty else { return }
    let present = Set(data.blocks.map(\.id))
    let edited = Set(replaced.map(\.id))
    var blocks = data.blocks.filter { !edited.contains($0.id) }
    for var block in target {
      // Deleted elsewhere since, which wins over bringing back an older edit.
      guard present.contains(block.id) || !edited.contains(block.id),
        let owner = project(block.projectID)
      else { continue }
      if let group = block.groupID, !owner.groups.contains(where: { $0.id == group }) {
        block.groupID = owner.groups.first?.id
      }
      blocks.append(block)
    }
    data.blocks = blocks
  }
  private func restore(_ target: [UndoHistory.Slot], from replaced: [UndoHistory.Slot]) {
    let edited = Dictionary(
      replaced.map { ($0.id, $0.item) }, uniquingKeysWith: { first, _ in first })
    // Bring back only what the action changed. The rest may have been synced or edited since.
    let slots = target.compactMap { slot -> UndoHistory.Slot? in
      guard var item = slot.item, let after = edited[slot.id] ?? nil else { return slot }
      // Deleted elsewhere since, which wins over bringing back an older edit.
      guard var now = task(slot.id) else { return nil }
      // The edit may predate syncing this list.
      if isSyncedReminder(now) {
        item.title = now.title
        item.deadline = now.deadline
      }
      now.apply(from: after, to: item)
      return .init(id: slot.id, index: slot.index, item: now)
    }
    // End the timer properly if its task disappears or is completed again.
    if let current, let slot = slots.first(where: { $0.id == current.id }),
      slot.item == nil || slot.item?.done == true
    {
      checkpoint()
      data.session = nil
    }
    let ids = Set(slots.map(\.id))
    let old = Dictionary(
      data.tasks.filter { ids.contains($0.id) }.map { ($0.id, $0) },
      uniquingKeysWith: { first, _ in first })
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
        item.groupID = owner.groups.first?.id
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
