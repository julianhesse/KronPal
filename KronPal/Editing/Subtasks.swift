import SwiftUI
import UniformTypeIdentifiers

/// Where a task stands when its subtasks are worked through one after another.
struct StepProgress {
  /// One line of the subtask list, in the order and nesting of the task.
  struct Row: Identifiable {
    let item: WorkItem
    let depth: Int
    /// Also true below a completed subtask.
    let done: Bool
    var id: UUID { item.id }
  }
  let rows: [Row]
  /// The picked subtask, or the first open one. Nil once only the task itself is left.
  let next: WorkItem?
  let done: Int
  let total: Int
}

/// How many of the steps right below a task are done.
struct StepCount: Equatable {
  let done: Int
  let total: Int
  var part: Double { Double(done) / Double(total) }
}

extension Store {
  /// Only for open tasks at the top level that have subtasks.
  func stepCount(of task: WorkItem) -> StepCount? {
    guard task.parentID == nil, !task.done else { return nil }
    let steps = children(task.id)
    return steps.isEmpty ? nil : StepCount(done: steps.count(where: \.done), total: steps.count)
  }

  /// Nil for a task without subtasks. Nested subtasks come before the subtask that holds them.
  func steps(of task: WorkItem) -> StepProgress? {
    var rows: [StepProgress.Row] = []
    var open: [WorkItem] = []
    func walk(_ id: UUID, depth: Int, closed: Bool) {
      for child in children(id) {
        let done = closed || child.done
        rows.append(.init(item: child, depth: depth, done: done))
        walk(child.id, depth: depth + 1, closed: done)
        if !done { open.append(child) }
      }
    }
    walk(task.id, depth: 0, closed: false)
    guard !rows.isEmpty else { return nil }
    let picked = data.session.flatMap { session in
      session.taskID == task.id ? open.first { $0.id == session.stepID } : nil
    }
    return StepProgress(
      rows: rows, next: picked ?? open.first, done: rows.count - open.count, total: rows.count)
  }
  var steps: StepProgress? { current.flatMap(steps(of:)) }

  /// Works on this subtask now. Afterwards the first open one is next again.
  func pickStep(_ item: WorkItem) { data.session?.stepID = item.id }

  /// Breaks down a task. A blank title adds nothing.
  func addStep(_ title: String, to task: WorkItem) { addSteps([title], to: task) }
  func addSteps(_ titles: [String], to task: WorkItem) {
    let clean = titles.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    guard !clean.isEmpty, self.task(task.id) != nil else { return }
    undoable(clean.count == 1 ? "Add subtask" : "Add subtasks") {
      for title in clean { addTask(title, parentID: task.id) }
    }
  }

  /// Completes the open subtask, or the task itself when none is left.
  func completeStep() {
    if let step = steps?.next { toggleDone(step) } else { complete() }
  }

  /// Tasks that share a parent, or a group at the top level, in the order they are shown.
  func siblings(_ item: WorkItem) -> [WorkItem] {
    data.tasks.filter {
      $0.parentID == item.parentID && $0.groupID == item.groupID && $0.projectID == item.projectID
    }
  }
  /// The next task up or down. Finished and open ones are listed apart, so they do not mix.
  func neighbor(_ item: WorkItem, _ step: Int) -> WorkItem? {
    let done = settled(item)
    let all = siblings(item).filter { settled($0) == done }
    guard let i = all.firstIndex(where: { $0.id == item.id }), all.indices.contains(i + step)
    else { return nil }
    return all[i + step]
  }
  func shift(_ item: WorkItem, _ step: Int) {
    if let target = neighbor(item, step) { reorder(item.id, to: target.id) }
  }
  /// Puts a task in the place of a sibling. Moving down lands after it, moving up before it.
  func reorder(_ id: UUID, to target: UUID) {
    guard let item = task(id) else { return }
    let all = siblings(item).map(\.id)
    guard let from = all.firstIndex(of: id), let to = all.firstIndex(of: target), from != to
    else { return }
    place(id, at: DropMark(item: .task(target), edge: from < to ? .bottom : .top))
  }
}

/// Lets a row be dragged to a new place among its siblings.
private struct Reorderable: ViewModifier {
  @Environment(Store.self) private var store
  let task: WorkItem
  @State private var targeted = false
  /// Only one drag exists at a time. Rows need it to know on which side the task will land.
  private static var dragged: UUID?

  func body(content: Content) -> some View {
    content
      .overlay(alignment: landsBelow ? .bottom : .top) {
        if targeted {
          Capsule().fill(KP.focus).frame(height: 2).offset(y: landsBelow ? 3.5 : -3.5)
            .allowsHitTesting(false)
        }
      }
      .planDrag(.task(task.id)) {
        Self.dragged = task.id
        PlanDrag.item = .task(task.id)
        return .outlineItem
      }
      .onDrop(
        of: [.outlineItem],
        delegate: Drop(
          accepts: {
            guard let id = Self.dragged, id != task.id else { return false }
            return store.siblings(task).contains { $0.id == id }
          }, targeted: $targeted,
          perform: {
            if let id = Self.dragged { store.reorder(id, to: task.id) }
            Self.dragged = nil
          }))
  }

  private var landsBelow: Bool {
    let all = store.siblings(task)
    guard targeted, let from = all.firstIndex(where: { $0.id == Self.dragged }),
      let to = all.firstIndex(where: { $0.id == task.id })
    else { return false }
    return from < to
  }

  private struct Drop: DropDelegate {
    let accepts: () -> Bool
    @Binding var targeted: Bool
    let perform: () -> Void
    func validateDrop(info: DropInfo) -> Bool { accepts() }
    func dropEntered(info: DropInfo) { targeted = accepts() }
    func dropExited(info: DropInfo) { targeted = false }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool {
      targeted = false
      guard accepts() else { return false }
      perform()
      return true
    }
  }
}

extension View {
  func reorderable(_ task: WorkItem) -> some View { modifier(Reorderable(task: task)) }
}

/// Reordering without a drag, for context menus.
struct MoveButtons: View {
  @Environment(Store.self) private var store
  let task: WorkItem
  var beforeMove: () -> Void = {}
  var body: some View {
    Button("Move Up") { move(-1) }.disabled(store.neighbor(task, -1) == nil)
    Button("Move Down") { move(1) }.disabled(store.neighbor(task, 1) == nil)
  }
  private func move(_ step: Int) {
    beforeMove()
    store.shift(task, step)
  }
}
