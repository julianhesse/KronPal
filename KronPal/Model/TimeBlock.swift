import Foundation

/// Time set aside for a project or one of its groups, without picking the tasks yet.
nonisolated struct TimeBlock: Codable, Identifiable, Hashable {
  static let defaultLength = 60
  var id = UUID()
  var projectID: UUID
  /// Nil for the whole project.
  var groupID: UUID?
  var start: Date
  var duration = defaultLength
  var end: Date { start.adding(minutes: duration) }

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

/// A free time to suggest for a task.
struct TimeOption: Hashable {
  let start: Date
  /// The name of the time block it is in.
  var block: String?
}
struct TimeSection: Identifiable {
  enum Day: String { case today = "Today", tomorrow = "Tomorrow", later = "Later" }
  let id: Day
  let options: [TimeOption]
}

extension Store {
  func block(_ id: UUID?) -> TimeBlock? { data.blocks.first { $0.id == id } }

  /// What to work on in this time, in the order of the project. Tasks with a time of their own from
  /// today on are already part of the plan.
  func openTasks(in block: TimeBlock, limit: Int = .max) -> [WorkItem] {
    let focused = data.session?.taskID
    let groups = project(block.projectID)?.withoutArchive.groups.map(\.id) ?? []
    var result: [WorkItem] = []
    for group in groups where block.groupID == nil || block.groupID == group {
      for item in data.tasks where item.groupID == group {
        // Like roots(in:), a step counts on its own if its parent is in another group.
        guard task(item.parentID)?.groupID != group, item.id != draftID,
          (item.start ?? .distantPast) < today, !ticked(item),
          focused.map({ contains($0, in: item.id) }) != true
        else { continue }
        result.append(item)
        if result.count == limit { return result }
      }
    }
    return result
  }

  /// Its project or group may have been archived or deleted on another device in the meantime.
  func canReserve(_ project: UUID, group: UUID?) -> Bool {
    guard let project = activeProjects.first(where: { $0.id == project }) else { return false }
    return group == nil || project.groups.contains { $0.id == group }
  }
  /// Sets time aside. Without a start, in the next free gap.
  @discardableResult func reserve(
    _ project: UUID, group: UUID? = nil, start: Date? = nil,
    length: Int = TimeBlock.defaultLength
  ) -> TimeBlock {
    let block = TimeBlock(
      projectID: project, groupID: group, start: start ?? freeSlot(length), duration: length)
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

  /// Gaps within working hours that are still ahead, starting on multiples of five minutes.
  func free(on date: Date, except id: UUID? = nil) -> [DateInterval] {
    let step: Double = 300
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
    for item in agenda(on: date) where item.id != id && item.takesTime {
      add(until: min(item.start, close))
      cursor = max(cursor, item.end)
    }
    add(until: close)
    return result
  }
  /// The next time this fits into the working hours of the next two weeks.
  func freeSlot(_ minutes: Int, except id: UUID? = nil) -> Date {
    for offset in 0..<14 {
      if let start = freeSlot(minutes, on: day(offset), except: id) { return start }
    }
    return nextSlot
  }
  /// The first time this fits into the working hours of a day.
  func freeSlot(_ minutes: Int, on date: Date, except id: UUID? = nil) -> Date? {
    for gap in free(on: date, except: id) {
      if let start = fit(minutes, in: gap) { return start }
    }
    return nil
  }
  /// The first quarter hour of the gap that leaves enough room.
  private func fit(_ minutes: Int, in gap: DateInterval) -> Date? {
    let start = Date(
      timeIntervalSinceReferenceDate: (gap.start.timeIntervalSinceReferenceDate / 900)
        .rounded(.up) * 900)
    return start.adding(minutes: minutes) <= gap.end ? start : nil
  }
  /// Times to pick from. In each section, those already set aside for its project come first.
  func timeOptions(
    _ minutes: Int, project: UUID? = nil, group: UUID? = nil, except id: UUID? = nil
  ) -> [TimeSection] {
    let reserved = data.blocks.filter {
      $0.projectID == project && ($0.groupID == nil || $0.groupID == group) && $0.end > now
    }.sorted { $0.start < $1.start }.compactMap { block in
      room(for: minutes, in: block, except: id).map {
        TimeOption(start: $0, block: data.name(of: block))
      }
    }
    func section(_ name: TimeSection.Day, _ days: Range<Int>, _ free: [Date]) -> TimeSection {
      let (from, to) = (day(days.lowerBound), day(days.upperBound))
      return TimeSection(
        id: name,
        options: reserved.filter { $0.start >= from && $0.start < to }.prefix(2)
          + free.map { TimeOption(start: $0) })
    }
    // One in the morning and one in the afternoon are enough for the days further ahead.
    var later: [Date] = []
    for offset in 2..<14 where later.count < 6 {
      let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day(offset))!
      let starts = freeStarts(minutes, on: day(offset), except: id)
      later += [starts.first { $0 < noon }, starts.first { $0 >= noon }].compactMap { $0 }
    }
    return [
      section(.today, 0..<1, spread(freeStarts(minutes, on: today, except: id))),
      section(.tomorrow, 1..<2, spread(freeStarts(minutes, on: day(1), except: id))),
      section(.later, 2..<14, Array(later.prefix(6))),
    ]
  }
  /// Where each gap of the day begins, and every two hours in long ones.
  private func freeStarts(_ minutes: Int, on date: Date, except id: UUID?) -> [Date] {
    free(on: date, except: id).flatMap { gap in
      var result: [Date] = []
      var rest = gap
      while let start = fit(minutes, in: rest) {
        result.append(start)
        let next = start.addingTimeInterval(max(7200, Double(minutes) * 60))
        guard next < gap.end else { break }
        rest = DateInterval(start: next, end: gap.end)
      }
      return result
    }
  }
  /// At most four, from the first to the last.
  private func spread(_ dates: [Date]) -> [Date] {
    dates.count <= 4 ? dates : (0..<4).map { dates[$0 * (dates.count - 1) / 3] }
  }
  /// Where it fits between what is already planned inside of a time block.
  private func room(for minutes: Int, in block: TimeBlock, except id: UUID?) -> Date? {
    var cursor = max(block.start, now)
    for item in agenda where item.end > cursor && item.start < block.end && item.id != id {
      if case .block = item { continue }
      guard item.takesTime else { continue }
      if item.start > cursor,
        let start = fit(minutes, in: DateInterval(start: cursor, end: item.start))
      {
        return start
      }
      cursor = max(cursor, item.end)
    }
    guard cursor < block.end else { return nil }
    return fit(minutes, in: DateInterval(start: cursor, end: block.end))
  }
  func isFree(_ start: Date, _ minutes: Int, except id: UUID? = nil) -> Bool {
    let end = start.adding(minutes: minutes)
    return !(agenda(on: start) + agenda(on: end)).contains {
      $0.id != id && $0.takesTime && $0.start < end && $0.end > start
    }
  }
}
