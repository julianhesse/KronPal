import Foundation

/// Projects and groups the user put away. Nothing in them is deleted, but their open tasks and the
/// time set aside for them no longer show up in lists, on the calendar or for AI apps.
nonisolated struct Archive {
  /// Archived projects and groups.
  private let ids: Set<UUID>
  init(_ projects: [Project]) {
    ids = Set(
      projects.filter { $0.archived != nil }.map(\.id)
        + projects.flatMap(\.groups).filter { $0.archived != nil }.map(\.id))
  }
  func contains(_ task: WorkItem) -> Bool { contains(task.projectID, task.groupID) }
  func contains(_ block: TimeBlock) -> Bool { contains(block.projectID, block.groupID) }
  func contains(_ project: UUID?, _ group: UUID?) -> Bool {
    guard !ids.isEmpty else { return false }
    return project.map(ids.contains) == true || group.map(ids.contains) == true
  }
  /// Finished tasks stay on the calendar, as they show what was done when.
  func hides(_ task: WorkItem) -> Bool { !task.done && contains(task) }
}

nonisolated extension Project {
  /// Where tasks go that have no group of their own.
  var mainGroup: TaskGroup? { groups.first { $0.archived == nil } ?? groups.first }
  /// The project as it is shown, without its archived groups.
  var withoutArchive: Project {
    var copy = self
    copy.groups.removeAll { $0.archived != nil }
    return copy
  }
}

nonisolated extension Journal {
  var archive: Archive { Archive(projects) }
  /// When each archived project and group was archived.
  var archiveDates: [UUID: Date] {
    let dates =
      projects.map { ($0.id, $0.archived) }
      + projects.flatMap(\.groups).map { ($0.id, $0.archived) }
    return Dictionary(
      dates.compactMap { id, date in date.map { (id, $0) } }, uniquingKeysWith: { first, _ in first })
  }
  /// Archives a project or group, or brings it back without a date. A project always keeps a group
  /// for new tasks, so its last one cannot be archived. False if nothing changed.
  @discardableResult mutating func setArchived(_ id: UUID, _ date: Date?) -> Bool {
    if let p = projects.firstIndex(where: { $0.id == id }) {
      guard projects[p].archived != date else { return false }
      projects[p].archived = date
      return true
    }
    guard let p = projects.firstIndex(where: { $0.groups.contains { $0.id == id } }),
      let g = projects[p].groups.firstIndex(where: { $0.id == id }),
      projects[p].groups[g].archived != date,
      date == nil || projects[p].groups.contains(where: { $0.id != id && $0.archived == nil })
    else { return false }
    projects[p].groups[g].archived = date
    return true
  }
  /// Two devices can each archive a different group, which leaves none for new tasks.
  mutating func keepGroups() {
    for p in projects.indices
    where !projects[p].groups.isEmpty && projects[p].groups.allSatisfy({ $0.archived != nil }) {
      projects[p].groups[0].archived = nil
    }
  }
}

extension Store {
  /// Projects to work in and to choose from, without their archived groups.
  var activeProjects: [Project] {
    data.projects.filter { $0.archived == nil }.map(\.withoutArchive)
  }
  /// Archived last first.
  var archivedProjects: [Project] {
    data.projects.filter { $0.archived != nil }.sorted { $0.archived! > $1.archived! }
  }
  /// Puts a project or group away. A timer running in it ends, and its time is saved.
  func archive(_ id: UUID) {
    finishEditing()
    // As precise as it is saved, so that undo recognizes it after loading.
    let date = DateFormat.instant(DateFormat.instant(clock.read())) ?? clock.read()
    var next = data
    guard data.archiveDates[id] == nil, next.setArchived(id, date) else { return }
    savingTogether {
      endSession(in: next.archive)
      undoable("Archive") { data.setArchived(id, date) }
    }
    settleAlarm()
  }
  func unarchive(_ id: UUID) {
    undoable("Restore") { _ = data.setArchived(id, nil) }
  }
  /// Where a task can go when its place may have been archived on another device in the meantime:
  /// another group of the project, or the inbox.
  func openPlace(_ project: UUID?, _ group: UUID?) -> (project: UUID?, group: UUID?) {
    guard data.archive.contains(project, group) else { return (project, group) }
    guard let owner = self.project(project), owner.archived == nil else { return (nil, nil) }
    return (project, owner.mainGroup?.id)
  }
  func endSession(in archive: Archive) {
    guard let current, archive.contains(current) else { return }
    checkpoint()
    data.session = nil
  }
}
