import Observation
import Synchronization
import XCTest

@testable import KronPal

@MainActor final class DomainTests: XCTestCase {
  private var instant = Date(timeIntervalSince1970: 1_797_930_000)
  private func make(_ file: URL? = nil, calendar: Calendar = .current) -> Store {
    Store(
      clock: AppClock { [unowned self] in self.instant }, calendar: calendar, file: file,
      service: FakeCalendarService())
  }
  func testIdleClockObservation() {
    let midnight = Calendar.current.startOfDay(for: instant)
    instant = midnight - 90
    let s = make()
    let event = Appointment(title: "Train", start: midnight + 600, duration: 30)
    s.data.events = [
      Appointment(title: "Walk", start: midnight + 300, duration: 5, kind: .travel), event,
    ]
    s.addTask("Write", deadline: s.today)
    let changes = Mutex<Set<String>>([])
    func track(_ name: String, _ read: () -> Void) {
      withObservationTracking(read) {
        _ = changes.withLock { $0.insert(name) }
      }
    }
    track("minute") { _ = s.minute }
    track("today") { _ = s.today }
    track("tomorrow") { _ = s.day(1) }
    track("attention") { _ = s.attention }
    track("anytime") { _ = s.anytime }
    track("upcoming") { _ = s.upcoming }
    track("leave") {
      _ = s.pipRow
      _ = s.pipDetail(.event(event))
    }
    instant += 1
    s.tick()
    XCTAssertEqual(changes.withLock { $0 }, [])
    instant = midnight - 60
    s.tick()
    XCTAssertEqual(changes.withLock { $0 }, ["minute", "attention", "anytime", "upcoming", "leave"])
    instant = midnight
    s.tick()
    XCTAssertTrue(changes.withLock { $0.isSuperset(of: ["today", "tomorrow"]) })
    XCTAssertEqual(s.today, midnight)
    XCTAssertEqual(s.attention.first?.title, "Write")
  }
  func testClockAfterSleepAndRewind() {
    let midnight = Calendar.current.startOfDay(for: instant)
    instant = midnight - 10
    let s = make()
    s.start(s.addTask("Write"))
    instant += 1
    s.tick()
    XCTAssertEqual(s.timerText, "29:59")
    let later = s.day(4)
    instant = later + 125
    s.tick()
    XCTAssertEqual(s.awaySince, midnight - 9)
    XCTAssertEqual(s.today, later)
    XCTAssertEqual(s.minute, later + 120)
    instant = midnight - 0.5
    s.tick()
    XCTAssertEqual(s.day(1), midnight)
    XCTAssertEqual(s.minute, midnight - 60)
  }
  func testLeaveAlertBetweenMinutes() {
    instant = Calendar.current.startOfDay(for: instant) + 3600
    let s = make()
    let leave = instant + 15 * 60 + 30
    let event = Appointment(title: "Train", start: leave + 300, duration: 30)
    s.data.events = [
      Appointment(title: "Walk", start: leave, duration: 5, kind: .travel), event,
    ]
    s.start(s.addTask("Write"))
    s.addTask("Pack", start: instant + 30)
    XCTAssertEqual(s.pipRow, .next)
    instant += 30
    s.tick()
    XCTAssertEqual(s.pipRow, .leave)
    XCTAssertEqual(s.leaveText(event), "Leave in 15m")
    s.pause()
    instant = leave - 30
    s.tick()
    XCTAssertEqual(s.leaveText(event), "Leave now")
  }
  func testDemo() {
    let s = Store.demo()
    XCTAssertEqual(s.capacity(on: s.today).minutes, 365)
    XCTAssertEqual(s.timerText, "34:00")
    XCTAssertEqual(s.attention.count, 2)
    XCTAssertEqual(s.anytime.count, 2)
    let p = s.progress(s.data.projects[0])
    XCTAssertEqual(p.total, 11)
    XCTAssertEqual(p.done, 4)
    XCTAssertEqual(p.pace, 27)
    XCTAssertEqual(Int(p.invested / 60), 475)
    guard case .event(let event) = s.next else { return XCTFail() }
    XCTAssertEqual(event.title, "Dentist appointment")
    XCTAssertEqual(Int(round(s.leaveTime(event).timeIntervalSince(s.now) / 60)), 44)
  }
  func testSleepRelaunchAndQuit() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let a = make(url)
    let t = a.addTask("Write")
    a.start(t)
    instant += 500
    a.checkpoint()
    a.checkpoint()
    instant += 1200
    let b = make(url)
    XCTAssertFalse(b.running)
    XCTAssertEqual(b.elapsed, 500)
    b.resolveAway(worked: true)
    XCTAssertTrue(b.running)
    XCTAssertEqual(b.elapsed, 1700)
    b.pause()
    b.pause()
    instant += 100
    b.resume()
    instant += 60
    b.complete()
    let c = make(url)
    XCTAssertNil(c.current)
    XCTAssertEqual(c.invested(t.id), 1760)
    XCTAssertTrue(c.task(t.id)!.done)
  }
  func testSwitch() {
    let s = make()
    let a = s.addTask("A")
    let b = s.addTask("B")
    s.start(a)
    instant += 100
    s.start(b)
    instant += 20
    s.pause()
    XCTAssertEqual(s.invested(a.id), 100)
    XCTAssertEqual(s.invested(b.id), 20)
  }
  func testOvertimeAndFloor() {
    let s = make()
    s.start(s.addTask("Task", estimate: 3))
    instant += 35
    s.adjust(-5)
    XCTAssertEqual(s.remaining, 0)
    instant += 20
    s.tick()
    XCTAssertTrue(s.running)
    XCTAssertEqual(s.timerText, "+00:20")
    s.adjust(-5)
    XCTAssertEqual(s.remaining, -20)
    s.adjust(5)
    XCTAssertEqual(s.remaining, 280)
  }
  func testMidnightAndDST() {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/Berlin")!
    for (month, day, hours) in [(3, 29, 23), (10, 25, 25)] {
      instant = c.date(from: DateComponents(year: 2026, month: month, day: day, hour: 0))!
      let date = instant
      instant -= 60
      let s = make(calendar: c)
      let t = s.addTask("Night")
      s.start(t)
      instant = c.date(byAdding: .day, value: 1, to: date)! + 120
      s.tick()
      s.resolveAway(worked: true)
      s.pause()
      XCTAssertEqual(s.invested(t.id, on: date), Double(hours * 3600))
      XCTAssertEqual(s.invested(t.id, on: instant), 120)
      XCTAssertEqual(s.invested(t.id, on: date - 60), 60)
    }
  }
  func testExactLimitAndExclusions() {
    let s = make()
    s.addTask("A", estimate: 240, start: s.today)
    s.data.events = [
      Appointment(title: "Event", start: s.today + 240 * 60, duration: 220),
      Appointment(title: "Travel", start: s.today + 460 * 60, duration: 20, kind: .travel),
      Appointment(title: "Rest", start: s.today, duration: 90, kind: .rest),
      Appointment(title: "Holiday", start: s.today, duration: 1440, allDay: true),
    ]
    XCTAssertEqual(s.capacity(on: s.today).minutes, 480)
    XCTAssertFalse(s.capacity(on: s.today).over)
    XCTAssertNil(s.suggestion(on: s.today))
  }
  func testNoSuggestion() {
    let s = make()
    let active = s.addTask("Focus", estimate: 240, start: s.today)
    s.start(active)
    let done = s.addTask("Done", estimate: 100, start: s.today + 240 * 60)
    s.toggleDone(done)
    for offset in [-1, 0, 1] {
      s.addTask(
        "Due", estimate: 100, start: s.today + Double(440 + offset * 100) * 60,
        deadline: s.day(offset))
    }
    XCTAssertTrue(s.capacity(on: s.today).over)
    XCTAssertNil(s.suggestion(on: s.today))
  }
  func testMoveAndKeep() throws {
    let s = Store.demo(over: true)
    XCTAssertEqual(s.capacity(on: s.today).minutes, 500)
    let move = try XCTUnwrap(s.suggestion(on: s.today))
    XCTAssertEqual(move.task.title, "Laundry")
    s.move(move)
    XCTAssertEqual(s.capacity(on: s.today).minutes, 455)
    let b = Store.demo(over: true)
    b.keep(b.today)
    XCTAssertNil(b.suggestion(on: b.today))
    XCTAssertTrue(b.capacity(on: b.today).over)
  }
  func testSkipFullDay() {
    let s = make()
    s.addTask("A", estimate: 250, start: s.today)
    s.addTask("B", estimate: 250, start: s.today + 250 * 60)
    s.addTask("C", estimate: 480, start: s.day(1))
    XCTAssertEqual(s.suggestion(on: s.today)?.target, s.day(2) + 250 * 60)
  }
  func testOutline() {
    let s = make()
    let a = s.addTask("A")
    let b = s.addTask("B")
    let c = s.addTask("C", parentID: b.id)
    s.indent(b)
    XCTAssertEqual(s.children(a.id).first?.id, b.id)
    s.outdent(c)
    XCTAssertEqual(s.task(c.id)?.parentID, a.id)
    s.rename(b, "Changed")
    s.delete(a)
    XCTAssertTrue(s.data.tasks.isEmpty)
    s.undo()
    XCTAssertEqual(s.task(b.id)?.title, "Changed")
    XCTAssertEqual(s.children(a.id).count, 2)
  }
  func testOverlap() {
    let s = make()
    for (start, duration) in [(0, 60), (30, 45), (60, 30), (90, 30)] {
      s.addTask("Test", estimate: duration, start: s.today + Double(start * 60))
    }
    let layout = Placement.layout(s.agenda)
    XCTAssertEqual(layout.map(\.column), [0, 1, 0, 0])
    XCTAssertEqual(layout.map(\.columns), [2, 2, 2, 1])
  }
  func testFakeCalendar() async {
    let fake = FakeCalendarService()
    let s = Store(service: fake)
    fake.denied = [.reminders]
    await s.connect(.reminders)
    XCTAssertNotNil(s.errorMessage)
    XCTAssertFalse(s.connected(.reminders))
    fake.denied = []
    fake.reminders = [WorkItem(title: "Reminder", touched: instant, reminderID: "id")]
    await s.connect(.reminders)
    await s.connect(.reminders)
    XCTAssertEqual(s.data.tasks.count, 1)
    s.toggleDone(s.data.tasks[0])
    XCTAssertEqual(fake.completions["id"], true)
  }

  func testReminderImportAndRelaunch() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
    let service = FakeCalendarService()
    let open = WorkItem(title: "Open", touched: Date(), reminderID: "open")
    service.reminders = [
      open, WorkItem(title: "Old", done: true, touched: Date(), reminderID: "old"),
      WorkItem(title: "Gone", done: true, touched: Date(), reminderID: "gone"),
    ]
    let store = Store(file: url, service: service)
    await store.connect(.reminders)
    XCTAssertEqual(store.data.tasks.map(\.title), ["Open"])
    // Connection survives a relaunch, so completing still writes back.
    let again = Store(file: url, service: service)
    XCTAssertTrue(again.connected(.reminders))
    again.toggleDone(again.data.tasks[0])
    XCTAssertEqual(service.completions["open"], true)
    // Deleted in Reminders: untouched items disappear, scheduled ones stay as local tasks.
    service.reminders = []
    let planned = again.addTask("Planned", start: again.now)
    again.update(planned.id) { $0.reminderID = "gone" }
    await again.refreshConnection()
    XCTAssertEqual(again.data.tasks.map(\.title), ["Planned"])
    XCTAssertNil(again.data.tasks[0].reminderID)
  }
  func testSuggestionClearsExcess() {
    let store = Store.demo(over: true)
    let move = store.suggestion(on: store.today)
    XCTAssertEqual(move?.task.title, "Laundry")
    if let move { store.move(move) }
    XCTAssertFalse(store.capacity(on: store.today).over)
  }

  func testDeleteProject() throws {
    let store = Store.demo()
    let exam = store.data.projects[0]
    store.screen = .project(exam.id)
    store.deleteProject(exam.id)
    XCTAssertNil(store.current)
    XCTAssertEqual(store.screen, .overview)
    XCTAssertEqual(store.data.projects.map(\.name), ["Home", "KronPal app"])
    XCTAssertFalse(store.data.tasks.contains { $0.projectID == exam.id })
    XCTAssertFalse(store.data.notes.contains { $0.projectID == exam.id })
    XCTAssertFalse(store.data.tasks.isEmpty)
  }
  func testClockTextKeepsLeadingZeros() throws {
    let date = try XCTUnwrap(
      Calendar.current.date(
        from: DateComponents(year: 2026, month: 12, day: 22, hour: 9, minute: 5)))
    XCTAssertEqual(KP.time(date), "09:05")
  }
}
