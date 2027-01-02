import Foundation

extension Project {
  var isExam: Bool { name.lowercased().split(separator: " ").last == "exam" }
}

extension ProgressSummary {
  /// Long estimates are rounded, as they are only rough.
  var investedLine: String {
    KP.duration(Int(invested / 60)) + " of about "
      + KP.duration(estimate >= 300 ? ((estimate + 30) / 60) * 60 : estimate)
  }
}

extension Store {
  func daysLeft(_ project: Project) -> Int? {
    project.deadline.map {
      calendar.dateComponents([.day], from: today, to: day(0, from: $0)).day ?? 0
    }
  }
  func deadlineLine(_ project: Project) -> String {
    guard let date = project.deadline, let days = daysLeft(project) else { return "No deadline" }
    let label = project.isExam ? "Exam on " : "Due "
    return label + date.formatted(.dateTime.locale(Locale(identifier: "en_GB")).day().month(.wide))
      + ", " + Self.countdown(days)
  }
  static func countdown(_ days: Int) -> String {
    let count = "\(abs(days)) day" + (abs(days) == 1 ? "" : "s")
    return days == 0 ? "today" : days < 0 ? "\(count) ago" : "in \(count)"
  }
  func paceLine(_ project: Project) -> String {
    let summary = progress(project, without: draftID)
    guard let date = project.deadline, let pace = summary.pace else {
      return "Set a deadline to see your daily pace."
    }
    if day(0, from: date) < today { return "The deadline has passed." }
    if summary.total == 0 { return "Add tasks to see your daily pace." }
    if summary.done == summary.total { return "All tasks complete." }
    if pace == 0 { return "You’ve reached the estimated time." }
    return "About \(pace) minute\(pace == 1 ? "" : "s") a day gets you to the "
      + (project.isExam ? "exam" : "deadline") + " in time."
  }
}
