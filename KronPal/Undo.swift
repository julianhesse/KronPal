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
  struct Step {
    let name: String
    var before: [Slot] = []
    var after: [Slot] = []
    var oldTime: [Entry] = []
    var newTime: [Entry] = []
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
    let old = data.tasks
    let result = change()
    history.recording = false
    let new = data.tasks
    func map(_ tasks: [WorkItem]) -> [UUID: UndoHistory.Slot] {
      Dictionary(
        tasks.enumerated().map {
          ($0.element.id, .init(id: $0.element.id, index: $0.offset, item: $0.element))
        }, uniquingKeysWith: { first, _ in first })
    }
    let (from, to) = (map(old), map(new))
    let changed = Set(from.keys).union(to.keys).filter { from[$0]?.item != to[$0]?.item }
    guard !changed.isEmpty else { return result }
    let none = { UndoHistory.Slot(id: $0, index: 0, item: nil) }
    record(
      .init(
        name: name, before: changed.map { from[$0] ?? none($0) },
        after: changed.map { to[$0] ?? none($0) }))
    return result
  }
  func record(_ step: UndoHistory.Step) {
    history.undo.append(step)
    if history.undo.count > 100 { history.undo.removeFirst() }
    history.redo = []
  }
  func undo() {
    guard let step = history.undo.popLast() else { return }
    if !step.before.isEmpty { restore(step.before, from: step.after) }
    replaceTime(step.newTime, with: step.oldTime)
    history.redo.append(step)
  }
  func redo() {
    guard let step = history.redo.popLast() else { return }
    if !step.after.isEmpty { restore(step.after, from: step.before) }
    replaceTime(step.oldTime, with: step.newTime)
    history.undo.append(step)
  }

  private func restore(_ target: [UndoHistory.Slot], from replaced: [UndoHistory.Slot]) {
    let edited = Dictionary(
      replaced.map { ($0.id, $0.item) }, uniquingKeysWith: { first, _ in first })
    // Bring back only what the action changed. The rest may have been synced or edited since.
    let slots = target.map { slot -> UndoHistory.Slot in
      guard let item = slot.item, let after = edited[slot.id] ?? nil, var now = task(slot.id)
      else { return slot }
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
    data = copy
    if let last = lastCompleted, task(last.id)?.done != true { lastCompleted = nil }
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
