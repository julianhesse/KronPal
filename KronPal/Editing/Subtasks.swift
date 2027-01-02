import SwiftUI
import UniformTypeIdentifiers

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
