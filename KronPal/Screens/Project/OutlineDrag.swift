import SwiftUI
import UniformTypeIdentifiers

extension ProjectDetail {
  func drag(_ item: OutlineItem) -> NSItemProvider {
    endEditing()
    dragging = item
    dragStart = nil
    switch item {
    case .task(let id): PlanDrag.item = .task(id)
    case .group(let id): PlanDrag.item = .group(id)
    }
    dragCount += 1
    let count = dragCount
    autoscroll.begin(factor: store.data.dragScrollSpeed) {
      // The drop itself can arrive slightly after the button is released.
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(500))
        guard dragCount == count else { return }
        dragging = nil
        dropMark = nil
      }
    }
    return .outlineItem
  }
  /// Shown where the dragged task would land. Not on what the pointer carries, because on the calendar
  /// its subtasks stay behind.
  var dragNote: String? {
    guard case .task(let id) = dragging else { return nil }
    return store.company(of: id)
  }
  /// The result of dropping at a height, given as a fraction of the row. Nil when not possible.
  /// The shift is how far the pointer moved sideways since the drag began.
  func mark(over item: OutlineItem?, group: UUID, at fraction: CGFloat, shift: CGFloat)
    -> DropMark?
  {
    switch dragging {
    case nil: return nil
    case .group(let id):
      // The whole group is the target, so the dragged one takes its place.
      guard let from = project.groups.firstIndex(where: { $0.id == id }),
        let to = project.groups.firstIndex(where: { $0.id == group }), from != to
      else { return nil }
      return DropMark(item: .group(group), edge: from < to ? .bottom : .top)
    case .task(let id):
      guard let item, let moved = store.task(id) else { return nil }
      // A finished task that is sorted would stay where it is, but lose its place in the original
      // order. So it can only go to another group or parent.
      func moves(to group: UUID?, in parent: UUID?) -> Bool {
        !isFiled(moved) || (group, parent) != (moved.groupID, moved.parentID)
      }
      func moves(nextTo task: WorkItem) -> Bool { moves(to: task.groupID, in: task.parentID) }
      guard case .task(let other) = item else {
        return moves(to: group, in: nil) ? DropMark(item: item, edge: nil) : nil
      }
      guard let target = store.task(other), !store.contains(other, in: id) else { return nil }
      // Open tasks cannot go among the finished ones, they would show up elsewhere.
      func fits(_ task: WorkItem) -> Bool { !store.settled(task) || store.settled(moved) }
      if fraction <= 0.625, !fits(target) { return nil }
      // With both neighbours, the space between two tasks is three times as tall as the middle.
      if fraction < 0.375 {
        return moves(nextTo: target) ? DropMark(item: item, edge: .top) : nil
      }
      if fraction <= 0.625 {
        return moves(to: target.groupID, in: other) ? DropMark(item: item, edge: nil) : nil
      }
      // Below an unfolded task comes its first subtask, not its next sibling.
      if !folded.contains(other) || !query.isEmpty,
        let first = split(store.children(other)).rest.first(where: { $0.id != id })
      {
        return fits(target) && moves(nextTo: first)
          ? DropMark(item: .task(first.id), edge: .top) : nil
      }
      // Below the last subtask, the dragged row keeps its level unless it is moved sideways.
      let rows = visibleRows.filter { !store.contains($0, in: id) }
      let next = rows.firstIndex(of: other).flatMap { rows.dropFirst($0 + 1).first }
      let previous = store.predecessor(
        from: target, before: next, left: OutlineInset.left(store.depth(of: moved)) + shift)
      return fits(previous) && moves(nextTo: previous)
        ? DropMark(item: .task(previous.id), edge: .bottom) : nil
    }
  }
  func drop(_ mark: DropMark) {
    switch (dragging, mark.item) {
    case (.group(let id), .group(let target)): store.moveGroup(id, to: target)
    case (.task(let id), _):
      store.place(id, at: mark)
      if mark.edge == nil, case .task(let parent) = mark.item { folded.remove(parent) }
      showDone(around: id)
      selected = id
    default: break
    }
  }
}

extension NSItemProvider {
  /// Carries no data. The view that starts the drag remembers what is dragged.
  static var outlineItem: NSItemProvider { marker(.outlineItem) }
  /// Can only be dropped on the calendar.
  static func planItem(_ item: PlanDrag) -> NSItemProvider {
    PlanDrag.item = item
    return marker(.planItem)
  }
  private static func marker(_ type: UTType) -> NSItemProvider {
    let provider = NSItemProvider()
    provider.registerDataRepresentation(
      forTypeIdentifier: type.identifier, visibility: .ownProcess
    ) { done in
      done(Data(), nil)
      return nil
    }
    return provider
  }
}
extension UTType {
  /// Only used inside the app, so nothing dragged in from elsewhere matches it.
  static let outlineItem = UTType(
    exportedAs: "com.julianhesse.kronpal.outline-item", conformingTo: .data)
  static let planItem = UTType(
    exportedAs: "com.julianhesse.kronpal.plan-item", conformingTo: .data)
}

/// Fills the gap between two rows, where the dragged item will go.
struct DropLine: View {
  let edge: VerticalEdge?
  var note: String?
  /// How far the circle sticks out to the left.
  var overhang: CGFloat = 7
  @Binding var position: CGFloat
  var body: some View {
    Capsule().fill(KP.focus).frame(height: 4)
      .overlay(alignment: .leading) {
        Circle().fill(KP.canvas).stroke(KP.focus, lineWidth: 3).frame(width: 11, height: 11)
          .offset(x: -overhang)
      }
      .overlay(alignment: .trailing) { DropNote(text: note).padding(.trailing, 12) }
      // Centered on the boundary, so it looks the same from the row above and the row below.
      .onGeometryChange(for: CGFloat.self) {
        $0.frame(in: .named("outline")).midY
      } action: {
        position = $0
      }
      .offset(y: edge == .bottom ? 2 : -2).allowsHitTesting(false)
  }
}
/// Surrounds the task or group the dragged item will go into.
struct DropFrame: View {
  var note: String?
  var body: some View {
    RoundedRectangle(cornerRadius: 10).fill(KP.focus.opacity(0.2))
      .strokeBorder(KP.focus, lineWidth: 2)
      // Mostly below the edge, clear of the text in this row and the next.
      .overlay(alignment: .bottomTrailing) {
        DropNote(text: note).padding(.trailing, 12).offset(y: DropNote.height * 0.7)
      }.allowsHitTesting(false)
  }
}
/// Tells at the drop line or frame that subtasks come along.
private struct DropNote: View {
  static let height: CGFloat = 18
  let text: String?
  var body: some View {
    if let text {
      Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(.black)
        .padding(.horizontal, 8).frame(height: Self.height)
        .background(KP.focus, in: Capsule()).fixedSize()
    }
  }
}

extension View {
  /// Slides rows apart around the drop line. Only the drawing moves: if the drop areas moved too,
  /// the row under the pointer would change and the gap would flicker.
  func makesRoom(at line: CGFloat?) -> some View {
    visualEffect { content, geometry in
      let middle = geometry.frame(in: .named("outline")).midY
      return content.offset(y: line.map { middle < $0 ? -8 : 8 } ?? 0)
    }.animation(.smooth(duration: 0.28), value: line)
  }
  func dropTarget(_ detail: ProjectDetail, _ item: OutlineItem?, group: UUID) -> some View {
    modifier(OutlineDropTarget(detail: detail, item: item, group: group))
  }
}
private struct OutlineDropTarget: ViewModifier {
  let detail: ProjectDetail
  let item: OutlineItem?
  let group: UUID
  @State private var height: CGFloat = 1
  func body(content: Content) -> some View {
    content.contentShape(Rectangle())
      .onGeometryChange(for: CGFloat.self) {
        $0.size.height
      } action: {
        height = $0
      }
      .onDrop(
        of: [.outlineItem],
        delegate: OutlineDrop(detail: detail, item: item, group: group, height: height))
  }
}
private struct OutlineDrop: DropDelegate {
  let detail: ProjectDetail
  let item: OutlineItem?
  let group: UUID
  let height: CGFloat
  private func mark(_ info: DropInfo) -> DropMark? {
    // Every drop area starts at the left edge of the outline, so the positions are comparable.
    detail.mark(
      over: item, group: group, at: info.location.y / max(1, height),
      shift: info.location.x - (detail.dragStart ?? info.location.x))
  }
  func dropUpdated(info: DropInfo) -> DropProposal? {
    if detail.dragStart == nil { detail.dragStart = info.location.x }
    let next = mark(info)
    if detail.dropMark != next { detail.dropMark = next }
    return DropProposal(operation: next == nil ? .forbidden : .move)
  }
  /// The row entered next sets its own mark again on its first update.
  func dropExited(info: DropInfo) { detail.dropMark = nil }
  func performDrop(info: DropInfo) -> Bool {
    defer {
      detail.dropMark = nil
      detail.dragging = nil
    }
    guard let mark = mark(info) else { return false }
    detail.drop(mark)
    return true
  }
}
