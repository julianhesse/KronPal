import XCTest

@testable import KronPal

@MainActor final class OverviewTests: XCTestCase {
  func testStillOpenShowsOnlyUnfinishedBlocksOldestFirst() {
    let store = Store.demo()
    store.data = Journal()
    let parent = store.addTask("Write", estimate: 60, start: store.now - 3600)
    store.addTask("Inside", parentID: parent.id, start: store.now - 1800)
    let outside = store.addTask("Later step", parentID: parent.id, start: store.now - 900)
    let old = store.addTask("Yesterday", start: store.day(-1))
    store.toggleDone(store.addTask("Done", start: store.day(-2)))
    store.draftID = store.addTask("", start: store.today).id
    store.addTask("Future", start: store.now + 600)
    store.addTask("Anytime")
    XCTAssertEqual(store.stillOpen.map(\.id), [old.id, parent.id, outside.id])
    store.start(parent)
    XCTAssertFalse(store.stillOpen.contains { $0.id == parent.id })
    XCTAssertEqual(store.nextItems.map(\.id), store.upcoming.map(\.id))
    store.start(outside)
    XCTAssertEqual(store.next?.id, store.upcoming.first?.id)
  }

  func testStillOpenActionsUndoInOneStep() throws {
    let store = Store.demo()
    let task = store.addTask("Write", start: store.day(-4) + 12.5 * 3600)
    store.update(task.id) { $0.duration = 45 }
    let original = try XCTUnwrap(store.task(task.id))
    store.moveToTomorrow(original)
    XCTAssertEqual(store.task(task.id)?.start, store.day(1) + 12.5 * 3600)
    XCTAssertEqual(store.task(task.id)?.minutes, 45)
    store.undo()
    XCTAssertEqual(store.task(task.id), original)
    XCTAssertFalse(store.canUndo)
    store.removeTime(original)
    XCTAssertNil(store.task(task.id)?.start)
    XCTAssertNil(store.task(task.id)?.duration)
    XCTAssertEqual(store.task(task.id)?.estimate, 30)
    store.undo()
    XCTAssertEqual(store.task(task.id), original)
    XCTAssertFalse(store.canUndo)
  }

  func testStillOpenLabelsAndLastCompletedRow() {
    let store = Store.demo()
    let yesterday = store.day(-1) + 14 * 3600
    let recent = store.day(-6) + 14 * 3600
    let old = store.day(-7) + 14 * 3600
    XCTAssertEqual(store.plannedLabel(store.today + 9.5 * 3600), "Planned for 09:30")
    XCTAssertEqual(store.plannedLabel(yesterday), "Planned for yesterday, 14:00")
    XCTAssertEqual(
      store.plannedLabel(recent),
      "Planned for " + recent.formatted(.dateTime.weekday(.wide)) + ", 14:00")
    XCTAssertEqual(
      store.plannedLabel(old),
      "Planned for " + old.formatted(.dateTime.month().day().year()) + ", 14:00")

    let linger = DoneLinger()
    let task = store.addTask("Write", start: yesterday)
    linger.willToggle(task, in: "Still open", at: 0, detail: store.plannedLabel(yesterday))
    store.toggleDone(task)
    XCTAssertTrue(store.stillOpen.isEmpty)
    let rows = linger.rows(store.stillOpen, in: "Still open", store: store) { $0 }
    XCTAssertEqual(rows.map(\.id), [task.id])
    XCTAssertEqual(linger.detail(task.id), "Planned for yesterday, 14:00")
  }

  func testDaysOfEachCalendarView() {
    let calendar = Calendar(identifier: .gregorian)
    for month in 1...12 {
      let date = calendar.date(from: DateComponents(year: 2028, month: month, day: 15))!
      let dates = CalendarSpan.month.dates(date, calendar: calendar)
      XCTAssertEqual(dates.count % 7, 0)
      XCTAssertEqual(calendar.component(.weekday, from: dates[0]), 2)
      XCTAssertEqual(
        dates.filter { calendar.component(.month, from: $0) == month }.count,
        calendar.range(of: .day, in: .month, for: date)?.count)
    }
    let store = Store.demo()
    let week = CalendarSpan.week.dates(store.now, calendar: store.calendar)
    XCTAssertEqual(week, (-1...5).map { store.day($0) }, "Monday first")
    XCTAssertEqual(CalendarSpan.week.dates(store.day(5), calendar: store.calendar), week)
    XCTAssertEqual(CalendarSpan.day.dates(store.now, calendar: store.calendar), [store.today])
  }

  func testCreationAndValidation() throws {
    let store = Store.demo()
    store.data = Journal()
    var draft = TaskDraft(start: store.today)
    draft.title = "  "
    XCTAssertNil(draft.save(in: store))
    XCTAssertTrue(store.data.tasks.isEmpty)
    for value in ["", "-1", "0", "1.5", "abc"] {
      draft.estimate = value
      XCTAssertNil(draft.validEstimate)
    }
    draft.title = String(repeating: "Long title ", count: 100)
    draft.estimate = "10"
    let task = try XCTUnwrap(draft.save(in: store))
    XCTAssertEqual(task.estimate, 10)
    XCTAssertNil(task.start)
    XCTAssertEqual(store.anytime.count, 1)
    XCTAssertEqual(task.title, draft.name)
  }

  func testScheduleAndEdit() throws {
    let store = Store.demo()
    var draft = TaskDraft(start: store.day(1))
    draft.projectID = store.data.projects.first?.id
    draft.scheduled = true
    draft.length = 45
    XCTAssertEqual(draft.estimate, "45")
    draft.title = "  New  "
    let task = try XCTUnwrap(draft.save(in: store))
    XCTAssertEqual(task.title, "New")
    XCTAssertEqual(task.projectID, draft.projectID)
    var edit = TaskDraft(task, store: store)
    edit.start = store.day(2).addingTimeInterval(-300)
    edit.setEnd(store.day(2).addingTimeInterval(300), calendar: store.calendar)
    edit.title = " "
    let updated = try XCTUnwrap(edit.save(in: store))
    XCTAssertEqual(updated.id, task.id)
    XCTAssertEqual(updated.minutes, 10)
    XCTAssertEqual(updated.title, "New", "An emptied title keeps the old one")
    for offset in 1...2 {
      XCTAssertTrue(store.agenda(on: store.day(offset)).contains { $0.id == task.id })
    }
    edit = TaskDraft(updated, store: store)
    edit.scheduled = false
    edit.due = true
    edit.deadline = store.day(-1)
    let late = try XCTUnwrap(edit.save(in: store))
    XCTAssertNil(late.start)
    XCTAssertNil(late.duration)
    XCTAssertTrue(store.overdue(late))
    // A subtask cannot repeat, so it can have a deadline.
    let habit = store.addTask("Habit")
    store.setRhythm(habit.id, .standard)
    store.update(habit.id) { $0.parentID = task.id }
    edit = TaskDraft(try XCTUnwrap(store.task(habit.id)), store: store)
    edit.due = true
    edit.deadline = store.day(1)
    XCTAssertEqual(edit.save(in: store)?.deadline, store.day(1))
  }

  func testEndTimeWhenTheClocksChange() throws {
    var berlin = Calendar(identifier: .gregorian)
    berlin.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
    let format = DateFormat(berlin)
    func length(_ start: String, _ end: String) throws -> Int {
      var draft = TaskDraft(start: try XCTUnwrap(format.local(start)))
      draft.setEnd(try XCTUnwrap(format.local(end)), calendar: berlin)
      return draft.length
    }
    XCTAssertEqual(try length("2026-03-29T01:30:00", "2026-03-29T03:30:00"), 60)
    XCTAssertEqual(try length("2026-10-25T01:30:00", "2026-10-25T03:30:00"), 180)
    XCTAssertEqual(try length("2026-12-22T23:00:00", "2026-12-22T01:00:00"), 120)
    XCTAssertEqual(try length("2026-12-22T09:00:00", "2026-12-22T09:00:00"), 1440)
  }

  func testMovingToAnotherProjectTakesSubtasks() throws {
    let store = Store.demo()
    let task = try XCTUnwrap(store.current)
    let children = store.children(task.id).map(\.id)
    let home = store.data.projects[1]
    var draft = TaskDraft(task, store: store)
    draft.projectID = home.id
    draft.groupID = home.groups[0].id
    draft.save(in: store)
    XCTAssertEqual(store.children(task.id).map(\.id), children)
    XCTAssertTrue(([task.id] + children).allSatisfy { store.task($0)?.projectID == home.id })
    XCTAssertTrue(store.running)
  }

  func testSlotSelection() {
    func slot(_ a: CGFloat, _ b: CGFloat) -> [Int] {
      let s = SlotSelection(from: a, to: b, hour: 60)
      return [s.start, s.length]
    }
    XCTAssertEqual(slot(560, 561), [540, 60])  // Click at 09:20
    XCTAssertEqual(slot(575, 575), [570, 60])  // Click at 09:35
    XCTAssertEqual(slot(545, 625), [540, 90])  // Drag down
    XCTAssertEqual(slot(625, 545), [540, 90])  // Drag up
    XCTAssertEqual(slot(1435, 1435), [1380, 60])
    XCTAssertEqual(slot(1400, 2000), [1395, 45])
  }

  func testEditorClosing() throws {
    let store = Store.demo()
    let editor = TaskEditor()
    let count = store.data.tasks.count
    editor.open(TaskDraft(start: store.now), at: .slot(store.today), in: store)
    editor.close(in: store)
    XCTAssertEqual(store.data.tasks.count, count, "An untitled new task is discarded")
    let task = try XCTUnwrap(store.data.tasks.first)
    editor.open(TaskDraft(task, store: store), at: .panel(task.id), in: store)
    editor.draft?.title = "Escaped"
    editor.close(in: store, save: false)
    XCTAssertEqual(store.task(task.id)?.title, task.title)
    editor.open(TaskDraft(task, store: store), at: .panel(task.id), in: store)
    editor.draft?.title = "Saved"
    store.delete(task)
    editor.close(in: store)
    XCTAssertNil(store.task(task.id), "Closing must not bring back a deleted task")
    // Escape keeps a new task once it has a name, but drops changes to an old one.
    editor.open(TaskDraft(start: store.now), at: .slot(store.today), in: store)
    editor.draft?.title = " "
    editor.escape(in: store)
    XCTAssertEqual(store.data.tasks.count, count - 1)
    editor.open(TaskDraft(start: store.now), at: .slot(store.today), in: store)
    editor.draft?.title = "N"
    editor.escape(in: store)
    let new = try XCTUnwrap(store.data.tasks.last)
    XCTAssertEqual(new.title, "N")
    XCTAssertEqual(editor.selected, new.id)
    editor.open(TaskDraft(new, store: store), at: .panel(new.id), in: store)
    editor.draft?.title = "Changed"
    editor.escape(in: store)
    XCTAssertEqual(store.task(new.id)?.title, "N")
    editor.select(new.id)
    editor.delete(new, in: store)
    XCTAssertNil(store.task(new.id))
    XCTAssertNil(editor.selected)
    store.undo()
    XCTAssertEqual(store.task(new.id)?.title, "N")
    // Quitting saves what is still open.
    var draft = TaskDraft(start: store.now)
    draft.title = "Unsaved"
    editor.open(draft, at: .slot(store.today), in: store)
    store.editors[UUID()] = { editor.close(in: store) }
    store.quit()
    XCTAssertEqual(store.data.tasks.last?.title, "Unsaved")
  }

  func testDraggingAcrossClockChanges() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
    let store = Store(calendar: calendar, service: FakeCalendarService())
    for (month, day, length) in [(3, 28, 120), (10, 31, 240)] {
      let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: month, day: day)))
      let slot = SlotSelection(from: 90, to: 270, hour: 60)
      let span = try XCTUnwrap(slot.span(on: date, calendar: calendar))
      XCTAssertEqual(span.start, date.adding(minutes: 90))
      XCTAssertEqual(span.length, length)
      XCTAssertEqual(store.gridHour(span.end, on: date), 4.5)
      let frame = store.gridFrame(span.start, span.end, on: date)
      XCTAssertEqual(frame.upperBound, 4.5 * HourGrid.hour - 1)
      func drag(_ mode: BlockDrag.Mode, _ minutes: Double) throws -> BlockDrag.Span {
        try XCTUnwrap(BlockDrag.result(
          of: span, mode: mode, days: 0, minutes: minutes, calendar: calendar))
      }
      let top = try drag(.top, 90)
      XCTAssertEqual(top.length, 90)
      XCTAssertEqual(top.end, span.end)
      let bottom = try drag(.bottom, -60)
      XCTAssertEqual(bottom.start, span.start)
      XCTAssertEqual(bottom.end, span.end.adding(minutes: -60))
      let ambiguous = try drag(.top, 60)
      XCTAssertEqual(ambiguous.start, date.adding(minutes: month == 3 ? 120 : 150))
    }
  }

  func testDragResults() throws {
    let store = Store.demo()
    let late = BlockDrag.Span(
      id: UUID(), start: store.day(0).addingTimeInterval(23 * 3600), length: 60)
    func result(_ mode: BlockDrag.Mode, _ days: Int, _ minutes: Double) throws -> [Int] {
      let r = try XCTUnwrap(
        BlockDrag.result(
          of: late, mode: mode, days: days, minutes: minutes, calendar: store.calendar))
      return [Int(r.start.timeIntervalSince(store.today) / 60), r.length]
    }
    XCTAssertEqual(try result(.move, 1, -58), [1440 + 1320, 60])
    XCTAssertEqual(try result(.move, 0, 90), [1470, 60], "Past midnight lands on the next day")
    XCTAssertEqual(try result(.bottom, 0, 37), [1380, 90])
    XCTAssertEqual(try result(.bottom, 0, -500), [1380, 15], "Never shorter than 15 minutes")
    XCTAssertEqual(try result(.top, 0, -30), [1350, 90])
    XCTAssertEqual(try result(.top, 0, 500), [1425, 15])
  }

  func testUndoAndRedo() throws {
    let store = Store.demo()
    let tasks = store.data.tasks
    let task = try XCTUnwrap(tasks.first { $0.title == "Practice problems, set 3" })
    var draft = TaskDraft(task, store: store)
    draft.start = store.day(2)
    draft.save(in: store, as: "Move")
    XCTAssertEqual(store.undoTitle, "Undo Move")
    var new = TaskDraft(start: store.now)
    new.title = "New"
    let added = try XCTUnwrap(new.save(in: store))
    store.delete(try XCTUnwrap(store.current))
    XCTAssertEqual(store.undoTitle, "Undo Delete")
    store.undo()
    store.undo()
    XCTAssertEqual(store.redoTitle, "Redo New Task")
    XCTAssertNil(store.task(added.id))
    XCTAssertEqual(store.task(task.id)?.start, store.day(2))
    store.undo()
    XCTAssertEqual(store.data.tasks, tasks, "Everything is back, in the same order")
    XCTAssertFalse(store.canUndo)
    store.redo()
    store.redo()
    XCTAssertEqual(store.task(added.id)?.title, "New")
    store.addNote("Notes do not end up in the history")
    XCTAssertEqual(store.undoTitle, "Undo New Task")
    // An unchanged edit leaves no step behind.
    TaskDraft(try XCTUnwrap(store.task(task.id)), store: store).save(in: store)
    XCTAssertEqual(store.undoTitle, "Undo New Task")
  }

  func testUndoCompletionReopensReminderAndKeepsTime() async throws {
    let fake = FakeCalendarService()
    var time = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let store = Store(clock: AppClock(read: { time }), service: fake)
    fake.reminders = [WorkItem(title: "Test", touched: time, reminderID: "test")]
    await store.connect(.reminders)
    store.start(store.data.tasks[0])
    time += 300
    store.complete()
    XCTAssertEqual(fake.completions["test"], true)
    store.undo()
    XCTAssertEqual(fake.completions["test"], false)
    XCTAssertFalse(store.data.tasks[0].done)
    XCTAssertEqual(store.invested(store.data.tasks[0].id), 300, accuracy: 0.01)
  }

}
