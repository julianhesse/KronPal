import Foundation

/// Time set aside for a project or one of its groups, without picking the tasks yet.
nonisolated struct TimeBlock: Codable, Identifiable, Equatable {
  static let defaultLength = 60
  var id = UUID()
  var projectID: UUID
  /// Nil for the whole project.
  var groupID: UUID?
  var start: Date
  var duration = defaultLength
  var end: Date { start.addingTimeInterval(Double(duration) * 60) }

  func covers(_ task: WorkItem) -> Bool {
    task.projectID == projectID && (groupID == nil || task.groupID == groupID)
  }
}

nonisolated extension Journal {
  func name(of block: TimeBlock) -> String {
    guard let project = projects.first(where: { $0.id == block.projectID }) else { return "" }
    // The only group of a project says less than the project.
    guard project.groups.count > 1 else { return project.name }
    return project.groups.first { $0.id == block.groupID }?.name ?? project.name
  }
}

extension Store {
  func block(_ id: UUID?) -> TimeBlock? { data.blocks.first { $0.id == id } }

  /// What to work on in this time, in the order of the project. Tasks with a time of their own from
  /// today on are already part of the plan.
  func openTasks(in block: TimeBlock) -> [WorkItem] {
    let focused = data.session?.taskID
    let groups = project(block.projectID)?.groups.map(\.id) ?? []
    return groups.filter { block.groupID == nil || block.groupID == $0 }
      .flatMap { roots(in: $0) }.filter {
      !$0.done && $0.id != draftID && ($0.start ?? .distantPast) < today
        && focused.map { [id = $0.id] in contains($0, in: id) } != true
    }
  }

  /// Sets time aside. Without a start, in the next free gap.
  @discardableResult func reserve(
    _ project: UUID, group: UUID? = nil, start: Date? = nil
  ) -> TimeBlock {
    let block = TimeBlock(
      projectID: project, groupID: group, start: start ?? freeSlot(TimeBlock.defaultLength))
    undoable("Reserve Time") { data.blocks.append(block) }
    return block
  }
  func updateBlock(_ id: UUID, as action: String = "Edit", _ change: (inout TimeBlock) -> Void) {
    guard let i = data.blocks.firstIndex(where: { $0.id == id }) else { return }
    var copy = data.blocks[i]
    change(&copy)
    guard copy != data.blocks[i] else { return }
    undoable(action) { data.blocks[i] = copy }
  }
  func deleteBlock(_ id: UUID) {
    undoable("Delete") { data.blocks.removeAll { $0.id == id } }
  }

  // MARK: Free time

  /// Gaps within working hours that are still ahead, starting on multiples of the step.
  func free(on date: Date, step: Double = 300, except id: UUID? = nil) -> [DateInterval] {
    func at(_ minute: Int) -> Date {
      calendar.date(
        bySettingHour: minute / 60, minute: minute % 60, second: 0, of: day(0, from: date))!
    }
    // Round up, so a suggested start is never already in the past.
    func rounded(_ date: Date) -> Date {
      Date(
        timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / step)
          .rounded(.up) * step)
    }
    var cursor = max(at(data.openMinute), rounded(now))
    let close = at(data.closeMinute)
    var result: [DateInterval] = []
    func add(until end: Date) {
      if end.timeIntervalSince(cursor) >= step {
        result.append(DateInterval(start: cursor, end: end))
      }
    }
    for item in agenda(on: date) where item.id != id && !item.allDay {
      add(until: min(item.start, close))
      cursor = max(cursor, item.end)
    }
    add(until: close)
    return result
  }
  /// The next time this fits into the working hours of the next two weeks.
  func freeSlot(_ minutes: Int, except id: UUID? = nil) -> Date {
    let quarter = 900.0
    for offset in 0..<14 {
      for gap in free(on: day(offset), except: id) {
        let start = Date(
          timeIntervalSinceReferenceDate: (gap.start.timeIntervalSinceReferenceDate / quarter)
            .rounded(.up) * quarter)
        if start.addingTimeInterval(Double(minutes) * 60) <= gap.end { return start }
      }
    }
    return nextSlot
  }
  func isFree(_ start: Date, _ minutes: Int, except id: UUID? = nil) -> Bool {
    let end = start.addingTimeInterval(Double(minutes) * 60)
    return !(agenda(on: start) + agenda(on: end)).contains {
      $0.id != id && !$0.allDay && $0.start < end && $0.end > start
    }
  }
}
