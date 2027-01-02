import SwiftUI

enum OutlineItem: Hashable {
  case task(UUID), group(UUID)
}
/// Where a dragged item would land. Without an edge it goes inside the item.
struct DropMark: Equatable {
  var item: OutlineItem
  var edge: VerticalEdge?
}

extension Store {
  /// Done, with nothing left to do below it.
  func settled(_ task: WorkItem) -> Bool {
    task.done && children(task.id).allSatisfy(settled)
  }
  /// The task itself or one of its subtasks at any depth.
  func contains(_ id: UUID, in root: UUID) -> Bool {
    var next: UUID? = id
    var seen = Set<UUID>()
    while let id = next, seen.insert(id).inserted {
      if id == root { return true }
      next = task(id)?.parentID
    }
    return false
  }
  /// Says what else moves with a task in the outline, also when it is folded. Nil without subtasks.
  func company(of id: UUID) -> String? {
    let count = descendants(of: id).count
    return count == 0 ? nil : count == 1 ? "with 1 subtask" : "with \(count) subtasks"
  }
  /// How many tasks are above this one.
  func depth(of task: WorkItem) -> Int {
    parents(of: task).prefix { $0.groupID == task.groupID }.count
  }
  /// The task a dragged one should follow when it lands below the last row of one or more
  /// branches: the row itself, or one of its parents if the dragged row is further to the left.
  func predecessor(from row: WorkItem, before next: UUID?, left: CGFloat) -> WorkItem {
    var result = row
    var level = depth(of: row)
    while level > 0, let parent = task(result.parentID),
      left < (OutlineInset.left(level) + OutlineInset.left(level - 1)) / 2,
      // More of this branch follows, so a task can only leave it further down.
      next.map({ contains($0, in: parent.id) }) != true
    {
      result = parent
      level -= 1
    }
    return result
  }
  /// Moves a task with its subtasks next to or into another task, or to the end of a group.
  @discardableResult func place(_ id: UUID, at mark: DropMark) -> Bool {
    guard var item = task(id) else { return false }
    let old = item
    var target: WorkItem?
    switch mark.item {
    case .group(let group):
      guard let owner = data.projects.first(where: { $0.groups.contains { $0.id == group } })
      else { return false }
      item.projectID = owner.id
      item.groupID = group
      item.parentID = nil
    case .task(let other):
      guard let found = task(other), !contains(other, in: id) else { return false }
      item.projectID = found.projectID
      item.groupID = found.groupID
      item.parentID = mark.edge == nil ? found.id : found.parentID
      if mark.edge != nil { target = found }
    }
    func siblings(_ tasks: [WorkItem]) -> [UUID] {
      tasks.filter {
        $0.projectID == item.projectID && $0.groupID == item.groupID && $0.parentID == item.parentID
      }.map(\.id)
    }
    var tasks = data.tasks
    tasks.removeAll { $0.id == id }
    let index = target.flatMap { t in tasks.firstIndex { $0.id == t.id } }
    // Undo only records tasks that changed, so a pure change of order has to count as one.
    item.touched = clock.read()
    tasks.insert(item, at: index.map { mark.edge == .bottom ? $0 + 1 : $0 } ?? tasks.count)
    guard siblings(tasks) != siblings(data.tasks) else { return false }
    if old.groupID != item.groupID || old.projectID != item.projectID {
      for i in tasks.indices where contains(tasks[i].id, in: id) {
        tasks[i].projectID = item.projectID
        tasks[i].groupID = item.groupID
      }
    }
    undoable("Move") { data.tasks = tasks }
    return true
  }
  /// Moves a group to the position another group of the same project has now.
  func moveGroup(_ id: UUID, to target: UUID) {
    guard
      let p = data.projects.firstIndex(where: { $0.groups.contains { $0.id == id } }),
      let from = data.projects[p].groups.firstIndex(where: { $0.id == id }),
      let to = data.projects[p].groups.firstIndex(where: { $0.id == target }), from != to
    else { return }
    var groups = data.projects[p].groups
    groups.insert(groups.remove(at: from), at: to)
    data.projects[p].groups = groups
  }
}

/// How far rows are indented at each depth.
enum OutlineInset {
  static func step(_ depth: Int) -> CGFloat { depth < 5 ? 38 : 8 }
  static func left(_ depth: Int) -> CGFloat { (0...max(0, depth)).reduce(0) { $0 + step($1) } }
}
