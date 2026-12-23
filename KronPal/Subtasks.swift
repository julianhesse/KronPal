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

extension Store {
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
  func neighbor(_ item: WorkItem, _ step: Int) -> WorkItem? {
    let all = siblings(item)
    guard let i = all.firstIndex(where: { $0.id == item.id }), all.indices.contains(i + step)
    else { return nil }
    return all[i + step]
  }
  func shift(_ item: WorkItem, _ step: Int) {
    if let target = neighbor(item, step) { reorder(item.id, to: target.id) }
  }
  /// Puts a task in the place of a sibling. Moving down lands after it, moving up before it.
  func reorder(_ id: UUID, to targetID: UUID) {
    guard id != targetID, let item = task(id),
      siblings(item).contains(where: { $0.id == targetID }),
      let from = data.tasks.firstIndex(where: { $0.id == id }),
      let to = data.tasks.firstIndex(where: { $0.id == targetID })
    else { return }
    var tasks = data.tasks
    var moved = tasks.remove(at: from)
    moved.touched = clock.read()
    // Removing shifts later rows up by one, so the old index is already the right one.
    tasks.insert(moved, at: to)
    undoable("Move") { data.tasks = tasks }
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
          Capsule().fill(.white).frame(height: 2).offset(y: landsBelow ? 3.5 : -3.5)
            .allowsHitTesting(false)
        }
      }
      .onDrag {
        Self.dragged = task.id
        return NSItemProvider(object: task.id.uuidString as NSString)
      }
      .onDrop(
        of: [.plainText],
        delegate: Drop(
          accepts: {
            guard let id = Self.dragged, id != task.id else { return false }
            return store.siblings(task).contains { $0.id == id }
          }, targeted: $targeted,
          perform: { id in store.reorder(id, to: task.id) }))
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
    let perform: (UUID) -> Void
    func validateDrop(info: DropInfo) -> Bool { accepts() }
    func dropEntered(info: DropInfo) { targeted = accepts() }
    func dropExited(info: DropInfo) { targeted = false }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool {
      targeted = false
      guard accepts(), let provider = info.itemProviders(for: [.plainText]).first else {
        return false
      }
      // Read the task from the drop itself, so text dragged in from elsewhere moves nothing.
      _ = provider.loadObject(ofClass: NSString.self) { text, _ in
        guard let id = (text as? String).flatMap(UUID.init(uuidString:)) else { return }
        Task { @MainActor in perform(id) }
      }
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
  var body: some View {
    Button("Move Up") { store.shift(task, -1) }.disabled(store.neighbor(task, -1) == nil)
    Button("Move Down") { store.shift(task, 1) }.disabled(store.neighbor(task, 1) == nil)
  }
}
