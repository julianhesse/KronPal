import SwiftUI
import XCTest

@testable import KronPal

@MainActor final class TimeLogTests: XCTestCase {
  private var instant = Date()
  private var berlin: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
    return calendar
  }
  private func at(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    berlin.date(
      from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
  }
  private func makeStore(at date: Date? = nil) -> Store {
    instant = date ?? at(12, 22, 10)
    return Store(
      clock: AppClock { self.instant }, calendar: berlin, service: FakeCalendarService())
  }
  /// Small steps, so the gap is not taken for sleep.
  private func work(_ store: Store, minutes: Int) {
    for _ in 0..<minutes {
      instant += 60
      store.tick()
    }
  }

  func testOldLogsLoadAndKeepTheirIDs() throws {
    let store = makeStore()
    let task = UUID()
    let old = #"{"taskID":"\#(task)","day":\#(store.today.timeIntervalSinceReferenceDate),"seconds":90}"#
    let entries = try JSONDecoder().decode([Entry].self, from: Data("[\(old),\(old)]".utf8))
    XCTAssertNil(entries[0].start)
    XCTAssertNotEqual(entries[0].id, entries[1].id)
    store.data.log = entries
    XCTAssertEqual(store.invested(task, on: store.today), 180)
    let again = try JSONDecoder().decode([Entry].self, from: JSONEncoder().encode(entries))
    XCTAssertEqual(again, entries)
    let session = Data(#"{"taskID":"\#(task)","planned":60,"elapsed":5}"#.utf8)
    XCTAssertNil(try JSONDecoder().decode(Session.self, from: session).id)
  }

  func testTimePastMidnightCountsOnBothDays() throws {
    let store = makeStore(at: at(12, 22, 23, 50))
    let task = store.addTask("Write")
    store.start(task)
    work(store, minutes: 30)
    XCTAssertEqual(store.timeDays.map { $0.live?.seconds }, [1200, 600])
    XCTAssertEqual(store.invested(task.id, on: at(12, 22, 0)), 600)
    store.pause()
    XCTAssertEqual(store.data.log.map(\.start), [at(12, 22, 23, 50), at(12, 23, 0)])
    XCTAssertEqual(store.timeDays.map(\.seconds), [1200, 600])
    // Edited by hand, one entry can cover both days.
    store.deleteTime(store.data.log[1].id)
    XCTAssertEqual(store.elapsed, 600)
    var draft = TimeDraft(store.data.log[0])
    draft.setEnd(at(12, 23, 0, 20), calendar: berlin)
    XCTAssertTrue(store.saveTime(draft))
    XCTAssertEqual(store.data.log.count, 1)
    XCTAssertEqual(store.elapsed, 1800)
    XCTAssertEqual(store.timeDays.map(\.seconds), [1200, 600])
    XCTAssertEqual(store.invested(task.id, on: at(12, 23, 0)), 1200)
    XCTAssertEqual(store.invested(task.id), 1800)
  }

  func testDaysFollowTheTimeZone() throws {
    let store = makeStore()
    let task = store.addTask("Write")
    store.data.log = [
      Entry(taskID: task.id, day: at(12, 21, 0), seconds: 3600, start: at(12, 21, 21, 30))
    ]
    XCTAssertEqual(store.timeDays.map(\.seconds), [3600])
    var east = berlin
    east.timeZone = TimeZone(identifier: "Europe/Istanbul")!
    let moved = Store(
      data: store.data, clock: store.clock, calendar: east, service: FakeCalendarService())
    XCTAssertEqual(moved.timeDays.map(\.seconds), [1800, 1800])
    XCTAssertEqual(moved.invested(task.id), 3600)
  }

  func testEditedTimeCorrectsTheTimerAndCanBeUndone() throws {
    let store = makeStore()
    let task = store.addTask("Write", estimate: 60)
    let other = store.addTask("Read")
    store.start(task)
    work(store, minutes: 40)
    store.pause()
    let entry = try XCTUnwrap(store.data.log.first)

    // Forgot to pause: only 10 of the 40 minutes were work.
    var draft = TimeDraft(entry)
    draft.setEnd(at(12, 22, 10, 10), calendar: berlin)
    XCTAssertTrue(store.saveTime(draft))
    XCTAssertEqual(store.elapsed, 600)
    XCTAssertEqual(store.invested(task.id), 600)
    XCTAssertEqual(store.undoTitle, "Undo Edit Time")

    // The timer goes on. Undo brings back the old end and keeps the new time.
    store.resume()
    work(store, minutes: 5)
    store.undo()
    XCTAssertEqual(store.elapsed, 2700)
    store.pause()
    XCTAssertEqual(store.elapsed, 2700)
    XCTAssertEqual(store.invested(task.id), 2700)
    store.redo()
    XCTAssertEqual(store.elapsed, 900)

    var moved = TimeDraft(
      try XCTUnwrap(store.data.log.first { $0.start == entry.start }))
    moved.taskID = other.id
    store.saveTime(moved)
    XCTAssertEqual(store.elapsed, 300)
    XCTAssertEqual(store.invested(other.id), 600)
    store.undo()
    XCTAssertEqual(store.elapsed, 900)

    store.deleteTime(try XCTUnwrap(store.data.log.first { $0.start == entry.start }).id)
    XCTAssertEqual(store.elapsed, 300)
    store.undo()
    XCTAssertEqual(store.elapsed, 900)
    XCTAssertEqual(store.invested(task.id), 900)
  }

  func testUndoLeavesALaterSessionAlone() throws {
    let store = makeStore()
    let task = store.addTask("Write")
    let other = store.addTask("Read")
    store.start(task)
    work(store, minutes: 4)
    store.start(other)
    store.deleteTime(try XCTUnwrap(store.data.log.first).id)
    store.start(task)
    work(store, minutes: 3)
    XCTAssertEqual(store.elapsed, 180)
    store.undo()
    XCTAssertEqual(store.elapsed, 180)
    XCTAssertEqual(store.invested(task.id), 420)
  }

  func testCorrectingTimeOfALeftCountdown() throws {
    let store = makeStore()
    let task = store.addTask("Write", estimate: 60)
    store.start(task)
    work(store, minutes: 30)
    store.start(store.addTask("Read"))
    var draft = TimeDraft(try XCTUnwrap(store.data.log.first))
    draft.setEnd(at(12, 22, 10, 20), calendar: berlin)
    store.saveTime(draft)
    store.start(task)
    XCTAssertEqual(store.elapsed, 1200)
    store.undo()
    XCTAssertEqual(store.elapsed, 1800)
  }

  func testAddingTime() throws {
    let store = makeStore()
    let task = store.addTask("Write")
    store.start(task)
    work(store, minutes: 1)
    var draft = TimeDraft(now: store.now, calendar: berlin)
    XCTAssertFalse(store.saveTime(draft), "Without a task there is nothing to add")
    draft.taskID = task.id
    XCTAssertEqual(store.overlap(draft)?.taskID, task.id, "The running timer counts too")
    // Another day moves both ends.
    draft.setStart(at(12, 20, 9, 31), calendar: berlin)
    XCTAssertEqual(draft.end, at(12, 20, 10, 1))
    XCTAssertNil(store.overlap(draft))
    store.saveTime(draft)
    XCTAssertEqual(store.invested(task.id, on: at(12, 20, 0)), 1800)
    XCTAssertEqual(store.elapsed, 60)
    store.undo()
    XCTAssertTrue(store.data.log.isEmpty)
  }

  func testValidationAndExactSeconds() throws {
    let store = makeStore()
    let task = store.addTask("Write")
    let start = at(12, 22, 8) + 23
    let entry = Entry(taskID: task.id, day: store.today, seconds: 1801.5, start: start)
    let old = Entry(taskID: task.id, day: store.today, seconds: 95)
    store.data.log = [entry, old]

    var draft = TimeDraft(entry)
    draft.setEnd(at(12, 22, 8, 30), calendar: berlin)
    XCTAssertFalse(draft.changed, "Picking the same minute changes nothing")
    store.saveTime(draft)
    XCTAssertFalse(store.canUndo)
    draft.setStart(at(12, 22, 7, 30), calendar: berlin)
    store.saveTime(draft)
    XCTAssertEqual(store.data.log.last?.end, start + 1801.5)
    store.undo()

    draft = TimeDraft(entry)
    draft.setEnd(at(12, 22, 7), calendar: berlin)
    XCTAssertFalse(store.saveTime(draft))
    draft.setEnd(at(12, 22, 11), calendar: berlin)
    XCTAssertEqual(draft.problem(in: store), "The end is in the future.")

    var untimed = TimeDraft(old)
    untimed.setStart(at(12, 21, 0), calendar: berlin)
    store.saveTime(untimed)
    let moved = try XCTUnwrap(store.data.log.first { $0.id == old.id })
    XCTAssertEqual(moved.seconds, 95)
    XCTAssertEqual(moved.day, at(12, 21, 0))
    XCTAssertNil(moved.start)
    untimed = TimeDraft(moved)
    for text in ["", "0", "-5", "1.5", "99999999999999999"] {
      untimed.minutes = text
      XCTAssertNotNil(untimed.problem(in: store), text)
    }
    untimed.minutes = "1500"
    XCTAssertNil(untimed.problem(in: store))
    untimed.minutes = "45"
    XCTAssertEqual(untimed.seconds, 2700)
  }

  func testClockChanges() throws {
    let store = makeStore()
    let task = store.addTask("Write")
    // The day the clocks go back has 25 hours, the one they go forward 23.
    store.data.log = [
      Entry(taskID: task.id, day: at(10, 25, 0), seconds: 25 * 3600, start: at(10, 25, 0)),
      Entry(taskID: task.id, day: at(3, 29, 0), seconds: 24 * 3600, start: at(3, 29, 0)),
    ]
    XCTAssertEqual(store.timeDays.map(\.seconds), [25 * 3600, 3600, 23 * 3600])
    var draft = TimeDraft(store.data.log[0])
    XCTAssertEqual(draft.end, at(10, 26, 0))
    XCTAssertNil(draft.problem(in: store))
    // From 2:30 to 2:10 an hour later, when both exist twice.
    let night = Entry(
      taskID: task.id, day: at(10, 25, 0), seconds: 2400, start: at(10, 25, 0) + 2.5 * 3600)
    store.data.log = [night]
    draft = TimeDraft(night)
    let other = store.addTask("Read")
    draft.taskID = other.id
    XCTAssertTrue(store.saveTime(draft))
    XCTAssertEqual(store.data.log[0].seconds, 2400)
    XCTAssertEqual(store.data.log[0].start, night.start)
  }

  func testTimeOfRemovedTasks() async throws {
    let fake = FakeCalendarService()
    let store = Store(service: fake)
    fake.reminders = [WorkItem(title: "Call", touched: store.now, reminderID: "call")]
    await store.connect(.reminders)
    let call = try XCTUnwrap(store.data.tasks.first)
    let other = store.addTask("Read")
    let entry = Entry(taskID: call.id, day: store.today, seconds: 600)
    store.data.log = [entry]
    var draft = TimeDraft(entry)
    draft.taskID = other.id
    store.saveTime(draft)
    fake.reminders = []
    await store.refreshConnection()
    XCTAssertNil(store.task(call.id))
    // The time comes back, the task Apple Reminders removed does not.
    store.undo()
    XCTAssertNil(store.task(call.id))
    XCTAssertEqual(store.timeDays.first?.seconds, 600)
    var orphan = TimeDraft(store.data.log[0])
    orphan.minutes = "5"
    XCTAssertTrue(store.saveTime(orphan))
    orphan = TimeDraft(store.data.log[0])
    orphan.taskID = other.id
    store.delete(other)
    XCTAssertFalse(store.saveTime(orphan), "The new task was deleted meanwhile")
  }

  func testMistakesAreKeptUntilFixed() throws {
    let store = makeStore()
    let task = store.addTask("Write")
    store.data.log = [
      Entry(taskID: task.id, day: store.today, seconds: 1800, start: at(12, 22, 8))
    ]
    let editor = TimeEditor()
    func slice() throws -> TimeSlice { try XCTUnwrap(store.timeDays.first?.slices.first) }
    let id = try slice().entry.id
    editor.open(try slice(), in: store)
    editor.draft?.setEnd(at(12, 22, 7), calendar: berlin)
    editor.close(in: store)
    XCTAssertTrue(editor.isUnsaved(id))
    XCTAssertFalse(store.canUndo)
    editor.open(try slice(), in: store)
    XCTAssertEqual(editor.draft?.end, at(12, 22, 7))
    editor.draft?.setEnd(at(12, 22, 9), calendar: berlin)
    editor.close(in: store)
    XCTAssertFalse(editor.isUnsaved(id))
    XCTAssertEqual(store.invested(task.id), 3600)
    // Escape drops a mistake.
    editor.open(try slice(), in: store)
    editor.draft?.setEnd(at(12, 22, 7), calendar: berlin)
    editor.close(in: store, save: false)
    XCTAssertFalse(editor.isUnsaved(id))
    // Opening and closing the empty form leaves nothing behind.
    editor.openNew(in: store)
    editor.close(in: store)
    XCTAssertFalse(editor.isUnsaved(nil))
    XCTAssertEqual(store.data.log.count, 1)
  }

  func testLongHistoryStaysFast() {
    let store = makeStore()
    var journal = Journal()
    journal.tasks = (0..<2000).map { WorkItem(title: "Task \($0)", touched: store.now) }
    journal.log = (0..<20000).map { i in
      let start = store.now - Double(20000 - i) * 3600
      return Entry(
        taskID: journal.tasks[i % 2000].id, day: berlin.startOfDay(for: start), seconds: 1500,
        start: start)
    }
    journal.session = Session(
      taskID: journal.tasks[0].id, planned: 3600, since: store.now, seen: store.now)
    store.data = journal
    let clock = ContinuousClock()
    XCTAssertLessThan(clock.measure { XCTAssertGreaterThan(store.timeDays.count, 800) }, .seconds(1))
    // Ticks and other changes must not rebuild it.
    let warm = clock.measure {
      for _ in 0..<60 {
        instant += 60
        store.tick()
        XCTAssertGreaterThan(store.timeDays.count, 800)
      }
    }
    XCTAssertLessThan(warm, .milliseconds(500))
  }

  #if os(macOS)
    func testHistoryRenders() throws {
      let store = Store.demo()
      func shot(_ view: some View, _ name: String, _ size: NSSize) throws {
        let host = NSHostingView(
          rootView: view.environment(store).preferredColorScheme(.dark).foregroundStyle(.white))
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(host.fittingSize.width, size.width, name)
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
      }
      try shot(FocusPanel(page: .history), "history", NSSize(width: 320, height: 680))
      let slices = store.timeDays.flatMap(\.slices)
      for (name, timed) in [("timed", true), ("untimed", false)] {
        let editor = TimeEditor()
        editor.open(try XCTUnwrap(slices.first { ($0.start != nil) == timed }), in: store)
        try shot(
          TimePopover().environment(editor).background(KP.raised), name,
          NSSize(width: 320, height: 300))
      }
      let editor = TimeEditor()
      editor.openNew(in: store)
      try shot(
        TimePopover().environment(editor).background(KP.raised), "new",
        NSSize(width: 320, height: 460))
    }
  #endif
}
