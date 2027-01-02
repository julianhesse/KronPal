import Foundation

/// Where to pick a task from: a project, one of its groups, or without a project the inbox.
struct FocusPlace: Hashable {
  var projectID: UUID?
  /// Nil for the whole project.
  var groupID: UUID?

  func covers(_ task: WorkItem) -> Bool {
    task.projectID == projectID && (groupID == nil || task.groupID == groupID)
  }
}

/// Open tasks of one group. The inbox has no groups.
struct FocusList: Identifiable {
  let group: TaskGroup?
  let tasks: [WorkItem]
  var id: UUID? { group?.id }
}

extension Store {
  /// Shows the tasks to pick from. A running timer goes on until another task is started.
  func chooseFocus(in place: FocusPlace? = nil) {
    if let place { focusPlace = place }
    choosing = true
    screen = .focus
  }
  func focus(on block: TimeBlock) {
    answerAlarm(of: block)
    chooseFocus(in: FocusPlace(projectID: block.projectID, groupID: block.groupID))
  }
  /// The next visit begins with what is planned by then.
  func leaveFocus() {
    choosing = false
    if current == nil { focusPlace = nil }
  }

  private var runningBlock: TimeBlock? {
    let archive = data.archive
    return data.blocks.filter {
      $0.start <= minute && $0.end > minute && !archive.contains($0)
    }.max { $0.start < $1.start }
  }
  /// The time block that is running, if the task belongs to it, or its whole project.
  func place(of task: WorkItem) -> FocusPlace {
    if let block = runningBlock, block.covers(task) {
      return FocusPlace(projectID: block.projectID, groupID: block.groupID)
    }
    return FocusPlace(projectID: task.projectID)
  }
  /// What was picked, then what the plan says, then the first place with something to do.
  var currentPlace: FocusPlace {
    if let place = focusPlace {
      guard let id = place.projectID else { return place }
      if let project = activeProjects.first(where: { $0.id == id }) {
        let exists = project.groups.contains { $0.id == place.groupID }
        return exists ? place : FocusPlace(projectID: id)
      }
    }
    if let block = runningBlock {
      return FocusPlace(projectID: block.projectID, groupID: block.groupID)
    }
    if let task = current ?? nextTask, !data.archive.contains(task) { return place(of: task) }
    let places = [FocusPlace()] + activeProjects.map { FocusPlace(projectID: $0.id) }
    return places.first { place in focusLists(in: place).contains { !$0.tasks.isEmpty } }
      ?? FocusPlace()
  }
  /// Every open task at the top level, also those planned for later. The one in focus is left out.
  func focusLists(in place: FocusPlace) -> [FocusList] {
    func open(_ tasks: [WorkItem]) -> [WorkItem] {
      tasks.filter { !ticked($0) && $0.id != draftID && $0.id != data.session?.taskID }
    }
    guard let project = project(place.projectID)?.withoutArchive else {
      return [FocusList(group: nil, tasks: open(inbox.roots))]
    }
    return project.groups.filter { place.groupID == nil || place.groupID == $0.id }
      .map { FocusList(group: $0, tasks: open(roots(in: $0.id))) }
  }
}
