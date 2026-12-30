import Foundation

extension Store {
  /// A missing parent may come back, so leave the link alone.
  func roots(in group: UUID) -> [WorkItem] {
    let items = data.tasks.filter { $0.groupID == group }
    let ids = Set(items.map(\.id))
    return items.filter { $0.parentID.map(ids.contains) != true }
  }
  /// Starts or resumes a task and shows its timer.
  func focus(on task: WorkItem) {
    start(task)
    screen = .focus
  }
  /// One line about what is special right now: in focus, overdue, planned or due.
  func status(_ task: WorkItem) -> String? {
    if task.done { return nil }
    if current?.id == task.id {
      if !running { return "Focus paused" }
      return remaining < 0
        ? "In overtime" : "In focus until " + KP.time(now.addingTimeInterval(remaining))
    }
    if overdue(task) { return deadlineLabel(task) }
    return slotLabel(task) ?? deadlineLabel(task)
  }
  func slotLabel(_ task: WorkItem) -> String? {
    task.start.map {
      sessionLabel($0) + "–" + KP.time($0.addingTimeInterval(Double(task.minutes) * 60))
    }
  }
  func deadlineLabel(_ task: WorkItem) -> String? {
    if let habit = habit(task) { return dueLabel(habit) }
    guard let date = task.deadline else { return nil }
    guard overdue(task) else {
      return "Due " + date.formatted(.dateTime.month().day())
        + (dueTime(task).map { ", " + $0 } ?? "")
    }
    // A weekday alone is only clear within the last week.
    return "Overdue since "
      + (date >= day(-6)
        ? date.formatted(.dateTime.weekday(.wide))
        : date.formatted(.dateTime.month().day().year()))
  }
  /// The time of day of a deadline that has one, such as one from Apple Reminders.
  func dueTime(_ task: WorkItem) -> String? {
    task.deadline.flatMap { $0 == day(0, from: $0) ? nil : KP.time($0) }
  }
  func sessionLabel(_ date: Date) -> String { dayName(date) + ", " + KP.time(date) }
  func dayName(_ date: Date) -> String {
    let d = day(0, from: date)
    return d == today
      ? "Today"
      : d == day(1)
        ? "Tomorrow"
        : d > today && d < day(7)
          ? date.formatted(.dateTime.weekday(.wide)) : date.formatted(.dateTime.month().day())
  }
}
