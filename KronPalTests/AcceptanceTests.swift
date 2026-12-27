import XCTest

@testable import KronPal

@MainActor final class AcceptanceTests: XCTestCase {
  func testSuggestionThatOnlyHelpsPartly() {
    let time = Calendar.current.startOfDay(for: Date()) + 9 * 3600
    let s = Store(clock: AppClock { time }, service: FakeCalendarService())
    s.data.events = [Appointment(title: "Busy", start: s.today, duration: 510)]
    let inside = s.addTask("Inside", estimate: 15, start: s.today + 3600)
    XCTAssertNil(s.suggestion(on: s.today), "Moving \(inside.title) would free nothing")
    s.addTask("Flexible", estimate: 15, start: time)
    XCTAssertEqual(s.suggestion(on: s.today)?.relief, 15)
    XCTAssertEqual(s.suggestion(on: s.today)?.clears, false)
    // Nothing fits anywhere, and something is planned far ahead by mistake.
    s.data.tasks = []
    s.addTask("Too long", estimate: 600, start: time)
    s.addTask("Typo", start: s.day(300_000))
    let begin = ContinuousClock.now
    XCTAssertNil(s.suggestion(on: s.today))
    XCTAssertLessThan(ContinuousClock.now - begin, .seconds(1))
  }

  func testDeletedReminderStaysDeletedUntilUndo() async throws {
    let fake = FakeCalendarService()
    let s = Store(service: fake)
    fake.reminders = [WorkItem(title: "Test", touched: s.now, reminderID: "test")]
    await s.connect(.reminders)
    s.delete(try XCTUnwrap(s.data.tasks.first))
    await s.refreshConnection()
    XCTAssertTrue(s.data.tasks.isEmpty)
    XCTAssertTrue(fake.completions.isEmpty)
    s.undo()
    await s.refreshConnection()
    XCTAssertEqual(s.data.tasks.count, 1)
  }

  func testExternalCompletionKeepsTime() async throws {
    var time = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let fake = FakeCalendarService()
    let s = Store(clock: AppClock(read: { time }), service: fake)
    fake.reminders = [WorkItem(title: "Test", touched: time, reminderID: "test")]
    await s.connect(.reminders)
    s.start(s.data.tasks[0])
    time += 600
    fake.reminders[0].setDone(true)
    await s.refreshConnection()
    XCTAssertNil(s.current)
    XCTAssertEqual(s.invested(s.data.tasks[0].id), 600, accuracy: 0.01)
    XCTAssertTrue(fake.completions.isEmpty)
  }

  func testLargeStoreStaysResponsive() {
    let s = Store(service: FakeCalendarService())
    var journal = Journal()
    let project = Project(name: "Big", color: .blue, deadline: s.day(30))
    journal.projects = [project]
    journal.tasks = (0..<2000).map {
      WorkItem(
        title: "Task \($0)", projectID: project.id, groupID: project.groups[0].id,
        start: $0 % 2 == 0 ? s.now : nil, touched: s.now)
    }
    for i in 1000..<2000 { journal.tasks[i].parentID = journal.tasks[i - 1000].id }
    journal.log = (0..<20000).map {
      Entry(taskID: journal.tasks[$0 % 2000].id, day: s.day(-($0 % 7)), seconds: 60)
    }
    journal.events = (0..<3000).map {
      Appointment(title: "E", start: s.day(1) + Double($0) * 7200, duration: 30)
    }
    s.data = journal
    let done = (0..<5000).map { WorkItem(title: "\($0)", done: true, touched: s.now) }
    let begin = ContinuousClock.now
    XCTAssertEqual(s.anytime.count, 500)
    XCTAssertEqual(s.progress(project).invested, 1_200_000)
    XCTAssertEqual(
      (0..<7).reduce(0) { $0 + s.projectSeconds(project.id, on: s.day(-$1)) }, 1_200_000)
    XCTAssertEqual(journal.tasks.reduce(0) { $0 + s.children($1.id).count }, 1000)
    for _ in 0..<3 { XCTAssertNil(s.eventSoon) }
    XCTAssertEqual(Inbox(done).split().done.count, 5000)
    XCTAssertLessThan(ContinuousClock.now - begin, .seconds(1))
  }

  func testAwayGapWaitsForAnswer() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
    defer { try? FileManager.default.removeItem(at: url) }
    var time = Date(timeIntervalSinceReferenceDate: 800_000_000)
    func make() -> Store {
      Store(clock: AppClock(read: { time }), file: url, service: FakeCalendarService())
    }
    let a = make()
    let task = a.addTask("Write")
    a.start(task)
    // Normal use and short gaps count without a question.
    for _ in 0..<5 {
      time += 60
      a.tick()
    }
    time += 540
    a.tick()
    XCTAssertTrue(a.running)
    XCTAssertEqual(a.elapsed, 840)
    // Overnight sleep: time before it is kept, the gap is not counted, pressing pause is harmless.
    time += 8 * 3600
    a.pause()
    XCTAssertFalse(a.running)
    XCTAssertNotNil(a.awaySince)
    XCTAssertEqual(a.invested(task.id), 840)
    // The open question survives quitting, and "no" leaves the gap out and stays paused.
    let b = make()
    XCTAssertNotNil(b.awaySince)
    b.resolveAway(worked: false)
    XCTAssertNil(b.awaySince)
    XCTAssertFalse(b.running)
    XCTAssertEqual(b.invested(task.id), 840)
    b.resume()
    time += 60
    b.tick()
    XCTAssertEqual(b.invested(task.id), 900)
    // Crash without a final save, then "yes": the gap is counted exactly once.
    time += 3600
    let c = make()
    XCTAssertNotNil(c.awaySince)
    c.resolveAway(worked: true)
    c.pause()
    XCTAssertEqual(c.invested(task.id), 4500)
    XCTAssertEqual(c.elapsed, 4500)
  }
}
