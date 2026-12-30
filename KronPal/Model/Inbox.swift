import Foundation

/// The tasks without a project. Reminders can bring in hundreds, so subtasks are looked up in an
/// index instead of searching all tasks for each one.
struct Inbox {
  /// Top-level tasks, newest first.
  let roots: [WorkItem]
  private let children: [UUID: [WorkItem]]

  init(_ tasks: [WorkItem]) {
    var children: [UUID: [WorkItem]] = [:]
    for task in tasks {
      if let parent = task.parentID { children[parent, default: []].append(task) }
    }
    self.children = children
    let loose = tasks.filter { $0.projectID == nil }
    let ids = Set(loose.map(\.id))
    // A subtask whose parent is gone or lives in a project would otherwise not show up anywhere.
    roots = loose.reversed().filter { $0.parentID.map(ids.contains) != true }
  }
  /// The task followed by its subtasks at any depth.
  func rows(of task: WorkItem, depth: Int = 0) -> [(item: WorkItem, depth: Int)] {
    [(task, depth)] + (children[task.id] ?? []).flatMap { rows(of: $0, depth: depth + 1) }
  }
  /// Tasks are done once nothing below them is open. Those with a kept row still count as open.
  func split(keeping kept: Set<UUID> = []) -> (open: [WorkItem], done: [WorkItem]) {
    var open: [WorkItem] = []
    var done: [WorkItem] = []
    for root in roots {
      let stays = rows(of: root).contains { !$0.item.done || kept.contains($0.item.id) }
      if stays { open.append(root) } else { done.append(root) }
    }
    return (open, done)
  }
  var openCount: Int { split().open.count }
}

extension Store {
  var inbox: Inbox { Inbox(data.tasks) }
  /// Moves a task out of the inbox, together with its subtasks.
  func file(_ item: WorkItem, projectID: UUID, groupID: UUID?) {
    undoable("Move") { assign(item, projectID: projectID, groupID: groupID) }
  }
}
