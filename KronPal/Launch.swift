import Foundation

extension Store {
  static func launch(_ args: [String] = CommandLine.arguments) -> Store {
    func value(_ key: String) -> String? {
      guard let i = args.firstIndex(of: key), i + 1 < args.count else { return nil }
      return args[i + 1]
    }
    let store: Store
    if args.contains("--demo") || args.contains("--demo-over-limit") {
      store = demo(over: args.contains("--demo-over-limit"))
    } else if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
      || NSClassFromString("XCTestCase") != nil
    {
      store = Store(service: FakeCalendarService())
    } else {
      let dir =
        value("--data-dir").map { URL(fileURLWithPath: $0) }
        ?? URL.applicationSupportDirectory.appending(path: "KronPal")
      #if os(macOS)
        let service = AppleCalendarService()
      #else
        let service = FakeCalendarService()
      #endif
      store = Store(file: dir.appending(path: "journal.json"), service: service)
    }
    if value("--screen") == "focus" { store.screen = .focus }
    if value("--screen") == "inbox" { store.screen = .inbox }
    if value("--screen") == "project", let p = store.data.projects.first {
      store.screen = .project(p.id)
    }
    return store
  }
  static func demo(over: Bool = false) -> Store {
    let cal = Calendar.current
    let anchor = cal.date(
      from: DateComponents(year: 2026, month: 12, day: 22, hour: 9, minute: 41))!
    func at(_ offset: Int, _ minute: Int = 0) -> Date {
      cal.date(byAdding: .day, value: offset, to: cal.startOfDay(for: anchor))!.addingTimeInterval(
        Double(minute) * 60)
    }
    let s = Store(clock: .anchored(anchor), service: FakeCalendarService())
    let exam = Project(
      name: "Statistics exam", color: .blue, deadline: at(23),
      groups: ["Chapter summaries", "Practice problems", "Mock exams"].map { TaskGroup(name: $0) })
    let home = Project(name: "Home", color: .orange)
    let app = Project(name: "KronPal app", color: .green)
    s.data.projects = [exam, home, app]
    @discardableResult func add(
      _ name: String, _ minutes: Int, _ p: Project, _ time: Date? = nil, _ group: Int = 0,
      _ done: Bool = false, _ due: Date? = nil, _ parent: UUID? = nil
    ) -> UUID {
      let item = WorkItem(
        title: name, projectID: p.id, groupID: p.groups[group].id, parentID: parent,
        estimate: minutes, start: time, deadline: due, done: done, touched: anchor)
      s.data.tasks.append(item)
      return item.id
    }
    func log(_ id: UUID, _ offset: Int, _ minutes: Int, from start: Int? = nil) {
      s.data.log.append(
        Entry(
          taskID: id, day: at(offset), seconds: Double(minutes) * 60,
          start: start.map { at(offset, $0) }))
    }
    log(add("Chapter 1: Descriptive statistics", 110, exam, nil, 0, true), -6, 110)
    log(add("Chapter 2: Probability", 125, exam, nil, 0, true), -4, 125, from: 845)
    log(add("Chapter 3: Distributions", 94, exam, nil, 0, true), -3, 94, from: 560)
    let chapter = add("Chapter 4: Estimation", 75, exam, at(0, 540))
    s.data.session = Session(taskID: chapter, planned: 4500, since: at(0, 540))
    add("Read sections 4.1–4.3", 36, exam, nil, 0, true, nil, chapter)
    add("List key formulas", 20, exam, nil, 0, false, nil, chapter)
    add("Make flashcards", 15, exam, nil, 0, false, nil, chapter)
    add("Chapter 5: Testing", 90, exam, at(1, 540))
    log(add("Practice problems, set 1", 80, exam, at(-1, 540), 1, true), -1, 80, from: 540)
    let practice = add("Practice problems, set 2", 90, exam, nil, 1, false, at(-2))
    log(practice, -1, 25, from: 855)
    add("Set 2, part 1", 25, exam, at(-1, 855), 1, true, nil, practice)
    add("Practice problems, set 3", 90, exam, at(0, 780), 1)
    add("Practice problems, set 4", 90, exam, at(5, 600), 1)
    let mock = add("Mock exam 1", 120, exam, nil, 2, false, at(10))
    add("Mock exam 2", 120, exam, nil, 2, false, at(15))
    add("Renew passport", 30, home)
    s.data.tasks[s.data.tasks.count - 1].touched = at(-21)
    add("Reply to landlord", 10, home, nil, 0, false, at(0))
    add("Print old exams", 10, exam, nil, 2, false, at(0), mock)
    add("Wash the dishes", 30, home, at(0, 900), 0, false, at(0))
    add("Clean the flat", 105, home, at(2, 540))
    add("Wrap gifts", 60, home, at(1, 660))
    add("Groceries", 60, home, at(-1, 780), 0, true)
    add("Plan the day", 30, app, at(0, 510), 0, true)
    add("Timer screen", 90, app, at(-1, 930), 0, true)
    add("Calendar sync", 90, app, at(1, 840))
    add("Review flashcards", 60, exam, at(4, 660), 2, false, nil, mock)
    add("Draw app icon", 90, app, over ? at(0, 1020) : at(7, 1020))
    if over { add("Laundry", 45, home, at(0, 1110)) }
    for (i, title) in [
      "Design onboarding", "Test reminders", "Build project view", "Review settings",
      "Polish sidebar", "Add keyboard shortcuts", "Plan beta", "Check VoiceOver", "Write help",
      "Prepare screenshots", "Test sync", "Review estimates", "Add empty states", "Prepare release",
      "Write release notes", "Archive build",
    ].enumerated() { add(title, 30, app, nil, 0, false, at(8 + i)) }
    // Without a project, for the inbox.
    s.addTask("Book train tickets", estimate: 15, deadline: at(4))
    s.addTask("Ask about the gym membership", estimate: 10, start: at(6, 600))
    func event(
      _ name: String, _ offset: Int, _ minute: Int, _ length: Int,
      _ kind: Appointment.Kind = .event, _ all: Bool = false
    ) {
      s.data.events.append(
        Appointment(
          title: name, start: at(offset, minute), duration: length, kind: kind, allDay: all))
    }
    event("Team meeting", -1, 645, 105)
    event("Climbing", -1, 1080, 60)
    event("Leave at 10:25", 0, 625, 20, .travel)
    event("Dentist appointment", 0, 645, 60)
    event("Lunch break", 0, 720, 45, .rest)
    event("Call with Emily", 0, 960, 60)
    event("Christmas Eve", 2, 0, 1440, .event, true)
    event("Christmas Day", 3, 0, 1440, .event, true)
    event("Train home", 5, 1020, 80)
    s.addNote("One A4 formula sheet is allowed in the exam", projectID: exam.id)
    s.addNote("Ask Emily for her t-test summary", projectID: exam.id)
    s.addNote("Set 2, question 4: check the variance formula", projectID: exam.id)
    s.addNote("Ask Emily for her t-test summary")
    s.addNote("Buy wrapping paper")
    return s
  }
}
