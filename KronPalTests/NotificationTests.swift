import XCTest

@testable import KronPal

@MainActor final class NotificationTests: XCTestCase {
  private final class FakeNotices: NoticeService {
    var waiting: [String: Notice] = ["old": Notice(id: "old", title: "", body: "", date: .now)]
    var added = 0
    func removeAll() { waiting = [:] }
    func remove(_ ids: [String]) { for id in ids { waiting[id] = nil } }
    var isBroken = false
    func add(_ notice: Notice, failed: @escaping @MainActor @Sendable () -> Void) {
      if isBroken { return failed() }
      added += 1
      waiting[notice.id] = notice
    }
    func flush(_ done: @escaping @Sendable () -> Void) { done() }
    var titles: [String] { waiting.values.sorted { $0.date < $1.date }.map(\.title) }
  }
  private var instant = Calendar.current.date(
    from: DateComponents(year: 2026, month: 12, day: 22, hour: 10))!
  private func make() -> Store {
    let store = Store(clock: AppClock { self.instant }, service: FakeCalendarService())
    store.data.notifications = true
    return store
  }

  func testOnlyWhatStillNeedsOne() {
    let store = make()
    let write = store.addTask("Write", start: instant + 3600)
    store.addTask("Step", parentID: write.id, estimate: 10, start: instant + 3600)
    store.toggleDone(store.addTask("Done", start: instant + 3600))
    store.addTask("Earlier", start: instant - 60)
    store.addTask("Someday", deadline: store.day(1))
    store.addTask("Call", deadline: instant + 7200)
    store.data.events = [
      Appointment(title: "Dentist", start: instant + 5400, duration: 30),
      Appointment(title: "Holiday", start: store.day(1), duration: 1440, allDay: true),
    ]
    XCTAssertEqual(store.notices.map(\.title), ["Write", "Dentist", "Call"])
    XCTAssertEqual(
      store.notices.map(\.body), ["Time to start · 11:00–11:30", "In 10m · 11:30–12:00", "Due at 12:00"])
    XCTAssertEqual(store.notices[1].date, instant + 4800)
    store.start(write)
    XCTAssertEqual(store.notices.map(\.title), ["Dentist", "Call"], "It is being worked on")
    store.data.notifyEvents = nil
    store.data.notifyDeadlines = false
    XCTAssertTrue(store.notices.isEmpty)
    store.data.notifyEvents = 0
    XCTAssertEqual(store.notices.first?.date, instant + 5400)
    store.data.notifications = false
    XCTAssertTrue(store.notices.isEmpty)
  }

  func testOutdatedEventsStaySilentWithoutAccess() async {
    let store = make()
    let fake = FakeCalendarService()
    store.service = fake
    let system = FakeNotices()
    let notifier = Notifier(store, system)
    fake.events = [
      Appointment(title: "Dentist", start: instant + 3600, duration: 30, externalID: "a")
    ]
    await store.connect(.calendar)
    store.data.events.append(Appointment(title: "Own", start: instant + 3600, duration: 30))
    store.addTask("Write", start: instant + 7200)
    notifier.update()
    XCTAssertEqual(Set(system.titles), ["Dentist", "Own", "Write"])
    fake.denied = [.calendar]
    await store.cameBack()
    notifier.update()
    XCTAssertEqual(system.titles, ["Own", "Write"])
    fake.denied = []
    await store.cameBack()
    notifier.update()
    XCTAssertEqual(Set(system.titles), ["Dentist", "Own", "Write"])
  }

  func testArchivedTasksStaySilent() {
    let store = make()
    let project = Project(name: "Old", color: .blue)
    store.data.projects.append(project)
    store.addTask("Write", projectID: project.id, start: instant + 3600)
    store.addTask("Call", projectID: project.id, deadline: instant + 7200)
    XCTAssertEqual(store.notices.map(\.title), ["Write", "Call"])
    store.archive(project.id)
    XCTAssertTrue(store.notices.isEmpty)
    store.undo()
    XCTAssertEqual(store.notices.count, 2)
  }

  func testTheSystemFollowsThePlan() {
    let store = make()
    let system = FakeNotices()
    let notifier = Notifier(store, system)
    let task = store.addTask("Write", start: instant + 60)
    store.addTask("Call", start: instant + 600)
    notifier.update()
    XCTAssertEqual(system.titles, ["Write", "Call"], "Nothing is left from the last launch")
    XCTAssertEqual(system.added, 2)
    store.addNote("Unrelated")
    notifier.update()
    XCTAssertEqual(system.added, 2)
    store.rename(task, "Read")
    notifier.update()
    XCTAssertEqual(system.titles, ["Read", "Call"])
    // The alarm rings at the start, so the notification must be gone before it arrives.
    instant += 60
    store.tick()
    notifier.update()
    XCTAssertEqual(system.titles, ["Call"])
    store.undoable("Delete") { store.data.tasks = [] }
    notifier.finish()
    XCTAssertTrue(system.waiting.isEmpty)
  }

  func testWithoutTheAlarmTheNotificationGetsThrough() {
    let store = make()
    let system = FakeNotices()
    let notifier = Notifier(store, system)
    store.data.alarms = false
    let task = store.addTask("Write", start: instant + 60)
    notifier.update()
    XCTAssertEqual(system.waiting.values.first?.date, instant + 60)
    instant += 61
    store.tick()
    notifier.update()
    XCTAssertEqual(system.titles, ["Write"], "Not taken back while it is about to be shown")
    // Moved into the past, so neither time counts.
    store.update(task.id) { $0.start = self.instant - 5 }
    notifier.update()
    XCTAssertTrue(system.waiting.isEmpty)
    XCTAssertEqual(system.added, 1)
  }

  func testTheNotificationStaysWhenTheAlarmCannotRing() {
    let store = make()
    store.start(store.addTask("Long", estimate: 600))
    instant += 7200
    store.tick()
    XCTAssertNotNil(store.awaySince)
    store.addTask("Call", start: instant + 60)
    let system = FakeNotices()
    let notifier = Notifier(store, system)
    notifier.update()
    instant += 60
    store.tick()
    store.checkAlarm()
    notifier.update()
    XCTAssertNil(store.alarm)
    XCTAssertEqual(system.titles, ["Call"])
  }

  func testRefusedNotificationsAreSentAgain() {
    let store = make()
    let system = FakeNotices()
    let notifier = Notifier(store, system)
    store.addTask("Write", start: instant + 3600)
    system.isBroken = true
    notifier.update()
    system.isBroken = false
    notifier.finish()
    XCTAssertEqual(system.titles, ["Write"])
    // The old one must not stay when its replacement is refused.
    system.isBroken = true
    store.rename(store.data.tasks[0], "Read")
    notifier.update()
    XCTAssertTrue(system.waiting.isEmpty)
  }

  func testThoseThatAreDueLeaveRoomForAllOthers() {
    let store = make()
    store.data.alarms = false
    store.addTask("Due", start: instant - 10)
    for i in 1...70 { store.addTask("Task \(i)", start: instant + Double(i) * 3600) }
    XCTAssertEqual(store.notices.count { $0.date > store.now }, Store.noticeLimit)
  }

  func testLongPlansMoveUp() {
    let store = make()
    let system = FakeNotices()
    let notifier = Notifier(store, system)
    for i in 1...80 { store.addTask("Task \(i)", start: instant + Double(i) * 3600) }
    notifier.update()
    XCTAssertEqual(system.waiting.count, Store.noticeLimit)
    instant += 5 * 3600
    store.tick()
    notifier.update()
    XCTAssertEqual(system.waiting.count, Store.noticeLimit)
    XCTAssertEqual(system.titles.last, "Task 65")
  }
}
