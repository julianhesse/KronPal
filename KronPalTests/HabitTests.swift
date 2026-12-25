import XCTest

@testable import KronPal

@MainActor final class HabitTests: XCTestCase {
  /// Tuesday, 22 December 2026, 9:00 in the morning.
  private var instant = Calendar.current.date(
    from: DateComponents(year: 2026, month: 12, day: 22, hour: 9))!
  private var folder = URL.temporaryDirectory
  override func setUp() async throws {
    folder = .temporaryDirectory.appending(path: UUID().uuidString)
  }
  override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

  private func make(_ name: String? = nil, calendar: Calendar = .current) -> Store {
    Store(
      clock: AppClock { [unowned self] in self.instant }, calendar: calendar,
      file: name.map { folder.appending(path: $0 + ".sqlite") }, service: FakeCalendarService())
  }
  private func pass(_ days: Int, _ store: Store) {
    instant = Calendar.current.date(byAdding: .day, value: days, to: instant)!
    store.tick()
  }
  private func day(_ text: String) -> Day { Day(text)! }
  private func state(
    _ rhythm: Rhythm, since: String, _ days: [String], today: String
  ) -> HabitState {
    HabitState(rhythm, since: day(since), days: days.map(day), today: day(today))
  }

  // MARK: Days

  func testDaysCountWithoutTimeZones() {
    XCTAssertEqual(day("1970-01-01").number, 0)
    XCTAssertEqual(day("1969-12-31").number, -1)
    XCTAssertEqual(day("2026-12-25").weekday, 5)
    XCTAssertEqual(day("1969-12-28").weekday, 7)
    XCTAssertEqual(day("2028-02-29").text, "2028-02-29")
    XCTAssertNil(Day("2026-02-29"))
    XCTAssertNil(Day("2026-12-25T10:00:00"))
    XCTAssertEqual(day("2026-01-31").adding(1, .month).text, "2026-02-28")
    XCTAssertEqual(day("2028-02-29").adding(1, .year).text, "2029-02-28")
    XCTAssertEqual(day("2026-12-25").adding(2, .week).text, "2027-01-08")
  }
  func testDaysFollowTheClockOfTheUser() {
    for (zone, expected) in [
      ("Pacific/Auckland", "2026-12-26"), ("Europe/Berlin", "2026-12-25"),
      ("America/Los_Angeles", "2026-12-25"),
    ] {
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = TimeZone(identifier: zone)!
      // 25 December, 12:00 in UTC.
      let day = Day(DateFormat.instant("2026-12-25T12:00:00.000Z")!, in: calendar)
      XCTAssertEqual(day.text, expected)
      XCTAssertEqual(Day(day.date(in: calendar), in: calendar), day)
    }
    // Days with 23 and 25 hours.
    var berlin = Calendar(identifier: .gregorian)
    berlin.timeZone = TimeZone(identifier: "Europe/Berlin")!
    for text in ["2026-03-29", "2026-10-25"] {
      let start = day(text).date(in: berlin)
      XCTAssertEqual(Day(start, in: berlin).text, text)
      let end = berlin.date(byAdding: .day, value: 1, to: start)!.addingTimeInterval(-1)
      XCTAssertEqual(Day(end, in: berlin).text, text)
    }
  }

  // MARK: After a while

  func testHealthFallsUntilItIsDue() {
    func after(_ today: String) -> HabitState {
      state(.after(7, .day), since: "2026-12-01", ["2026-12-10"], today: today)
    }
    XCTAssertEqual(after("2026-12-10").health, 1)
    XCTAssertEqual(after("2026-12-13").health, 4.0 / 7, accuracy: 0.001)
    XCTAssertFalse(after("2026-12-15").isLow)
    XCTAssertTrue(after("2026-12-16").isLow)
    XCTAssertEqual(after("2026-12-17").health, 0)
    XCTAssertFalse(after("2026-12-17").isLate)
    XCTAssertTrue(after("2026-12-18").isLate)
    XCTAssertEqual(after("2026-12-30").due, day("2026-12-17"))
    // Never done: counts from the day it was set up.
    let new = state(.after(1, .month), since: "2026-01-31", [], today: "2026-01-31")
    XCTAssertEqual(new.due, day("2026-02-28"))
    XCTAssertEqual(new.health, 1)
  }
  func testOnTimeLeavesATenth() {
    let monthly = state(
      .after(1, .month), since: "2026-01-01", ["2026-02-04", "2026-03-08", "2026-04-01"],
      today: "2026-04-01")
    XCTAssertEqual(monthly.recent.map(\.onTime), [true, false, true])
    XCTAssertEqual(monthly.consistency, "2 of the last 3 on time")
    let weekly = state(
      .after(1, .week), since: "2026-01-01", ["2026-01-08", "2026-01-16"], today: "2026-01-16")
    XCTAssertEqual(weekly.recent.map(\.onTime), [true, false])
    XCTAssertNil(weekly.consistency, "Two times say little")
  }
  func testConsistencyLooksAtTheLastTen() {
    let days = [-30] + (0..<12).map { $0 * 2 }
    let start = day("2026-01-01")
    let habit = HabitState(
      .after(2, .day), since: start + -40, days: days.map { start + $0 }, today: start + 22)
    XCTAssertEqual(habit.consistency, "10 of the last 10 on time")
  }
  func testANewRhythmDoesNotJudgeThePast() {
    // Monthly until the 20th, then weekly. The days before do not count.
    let habit = state(
      .after(1, .week), since: "2026-03-20", ["2026-01-20", "2026-02-20", "2026-03-20"],
      today: "2026-03-20")
    XCTAssertEqual(habit.recent.map(\.onTime), [true])
  }

  // MARK: Fixed days

  func testFixedDaysCanBeMadeUp() {
    // Mondays, set up on Tuesday the 1st.
    func mondays(_ days: [String], today: String) -> HabitState {
      state(.on([1]), since: "2026-12-01", days, today: today)
    }
    XCTAssertEqual(mondays([], today: "2026-12-01").due, day("2026-12-07"))
    XCTAssertEqual(mondays([], today: "2026-12-07").health, 0)
    let missed = mondays([], today: "2026-12-09")
    XCTAssertEqual(missed.due, day("2026-12-07"))
    XCTAssertTrue(missed.isLate)
    // Done on Wednesday: late, but the next one is still on Monday.
    let late = mondays(["2026-12-09"], today: "2026-12-09")
    XCTAssertEqual(late.due, day("2026-12-14"))
    XCTAssertEqual(late.health, 1)
    XCTAssertEqual(late.recent.map(\.onTime), [false])
    // Sunday counts for the next day once the last one is done.
    let early = mondays(["2026-12-07", "2026-12-13"], today: "2026-12-13")
    XCTAssertEqual(early.due, day("2026-12-21"))
    XCTAssertEqual(early.recent.map(\.onTime), [true, true])
  }
  func testMissedFixedDaysDoNotPileUp() {
    let habit = state(.on([1]), since: "2026-12-01", ["2026-12-07"], today: "2026-12-30")
    XCTAssertEqual(habit.due, day("2026-12-28"))
    XCTAssertEqual(habit.recent.map(\.onTime), [true, false, false])
    XCTAssertEqual(habit.recent.map(\.wasDone), [true, false, false])
    XCTAssertEqual(habit.consistency, "1 of the last 3 on time")
  }
  func testSeveralFixedDays() {
    let rhythm = Rhythm.on([1, 4])
    let habit = state(rhythm, since: "2026-12-07", ["2026-12-07"], today: "2026-12-08")
    XCTAssertEqual(habit.due, day("2026-12-10"))
    XCTAssertEqual(habit.health, 2.0 / 3, accuracy: 0.001)
    XCTAssertEqual(rhythm.text, "Every Mon and Thu")
    XCTAssertEqual(Rhythm.on([1, 3, 5]).text, "Every Mon, Wed and Fri")
    let daily = state(
      .on(Set(1...7)), since: "2026-12-07", ["2026-12-07"], today: "2026-12-07")
    XCTAssertEqual(daily.due, day("2026-12-08"))
  }
  func testSettingUpAfterAFixedDayStartsWithTheNext() {
    // Set up and done on Wednesday. That is for the coming Monday, not the one before.
    let habit = state(.on([1]), since: "2026-12-09", ["2026-12-09"], today: "2026-12-09")
    XCTAssertEqual(habit.due, day("2026-12-21"))
    // A day added from before belongs to the Monday before.
    let known = state(.on([1]), since: "2026-12-09", ["2026-12-08"], today: "2026-12-09")
    XCTAssertEqual(known.due, day("2026-12-14"))
    XCTAssertTrue(known.recent.isEmpty)
  }

  func testANewRhythmStartsWithoutBeingLate() {
    // Done in February, weekly since 20 March.
    func weekly(_ today: String) -> HabitState {
      state(.after(1, .week), since: "2026-03-20", ["2026-02-20"], today: today)
    }
    XCTAssertEqual(weekly("2026-03-20").due, day("2026-03-20"))
    XCTAssertFalse(weekly("2026-03-20").isLate)
    XCTAssertEqual(weekly("2026-03-20").health, 0)
    XCTAssertTrue(weekly("2026-03-21").isLate)
    // Done daily, Mondays only since Wednesday the 9th. The coming Monday is still to do.
    let mondays = state(
      .on([1]), since: "2026-12-09", ["2026-12-07", "2026-12-08"], today: "2026-12-09")
    XCTAssertEqual(mondays.due, day("2026-12-14"))
    XCTAssertTrue(mondays.recent.isEmpty)
  }

  // MARK: Checking off

  func testUncheckingKeepsOtherEdits() throws {
    let s = make()
    var draft = TaskDraft(start: instant)
    draft.title = "Clean"
    draft.rhythm = .after(1, .week)
    draft.lastDone = Day(s.today, in: s.calendar)
    let task = try XCTUnwrap(draft.save(in: s))
    s.toggleDone(task)
    XCTAssertTrue(s.data.habitLog.isEmpty)
    XCTAssertEqual(s.task(task.id)?.title, "Clean", "Only the day is taken back")
    XCTAssertEqual(s.data.habits.count, 1)
  }
  func testRedoingACheckOffEndsTheTimer() throws {
    let s = make()
    let task = s.addTask("Clean")
    s.setRhythm(task.id, .after(1, .week))
    s.toggleDone(task)
    s.undo()
    s.start(task)
    instant += 600
    s.redo()
    XCTAssertNil(s.current)
    XCTAssertEqual(s.invested(task.id), 600, accuracy: 1)
    XCTAssertEqual(s.data.habitLog.count, 1)
  }

  func testCheckingOffStartsOver() throws {
    let s = make()
    let task = s.addTask("Clean", start: instant + 3600)
    let step = s.addTask("Kitchen", parentID: task.id)
    s.setRhythm(task.id, .after(1, .week))
    s.toggleDone(step)
    var heard = 0
    s.onComplete = { _, _ in heard += 1 }
    s.toggleDone(try XCTUnwrap(s.task(task.id)))
    let done = try XCTUnwrap(s.task(task.id))
    XCTAssertFalse(done.done)
    XCTAssertNil(done.start)
    XCTAssertTrue(s.ticked(done))
    XCTAssertEqual(heard, 1)
    XCTAssertEqual(s.task(step.id)?.done, false)
    XCTAssertEqual(s.habit(done)?.due, Day(s.day(7), in: s.calendar))
    s.undo()
    XCTAssertEqual(s.task(task.id)?.start, instant + 3600)
    XCTAssertEqual(s.task(step.id)?.done, true)
    XCTAssertTrue(s.data.habitLog.isEmpty)
    s.redo()
    XCTAssertEqual(s.data.habitLog.count, 1)
    XCTAssertNil(s.task(task.id)?.start)
  }
  func testCheckingOffAgainTakesItBack() throws {
    let s = make()
    let task = s.addTask("Clean", start: instant + 3600)
    s.setRhythm(task.id, .after(1, .week))
    s.toggleDone(task)
    s.toggleDone(task)
    XCTAssertTrue(s.data.habitLog.isEmpty)
    XCTAssertEqual(s.task(task.id)?.start, instant + 3600, "Its time comes back as well")
    // Also when something else happened in between.
    s.toggleDone(task)
    s.rename(task, "Clean up")
    s.toggleDone(task)
    XCTAssertTrue(s.data.habitLog.isEmpty)
    XCTAssertEqual(s.task(task.id)?.title, "Clean up")
    // The next day it is another time.
    s.toggleDone(task)
    pass(1, s)
    XCTAssertFalse(s.ticked(try XCTUnwrap(s.task(task.id))))
    s.toggleDone(task)
    XCTAssertEqual(s.data.habitLog.count, 2)
  }
  func testFocusTwiceOnOneDayCountsOnce() {
    let s = make()
    let task = s.addTask("Practice")
    s.setRhythm(task.id, .on(Set(1...7)))
    for _ in 0..<2 {
      s.start(task)
      instant += 600
      s.complete()
      XCTAssertNil(s.current)
      XCTAssertEqual(s.lastCompleted?.id, task.id)
      XCTAssertEqual(s.data.habitLog.count, 1)
    }
    XCTAssertEqual(s.invested(task.id), 1200, accuracy: 1)
  }
  func testDraftSetsRhythmAndLastDay() throws {
    let s = make()
    var draft = TaskDraft(start: instant)
    draft.title = "Dentist"
    draft.due = true
    draft.rhythm = .after(6, .month)
    draft.lastDone = day("2026-11-10")
    let task = try XCTUnwrap(draft.save(in: s))
    XCTAssertNil(task.deadline, "The rhythm decides when it is due")
    XCTAssertEqual(s.habit(task)?.due, day("2027-05-10"))
    var edit = TaskDraft(task, store: s)
    edit.lastDone = day("2026-11-03")
    XCTAssertEqual(edit.habit(.after(6, .month), in: s).due, day("2027-05-03"))
    edit.save(in: s)
    XCTAssertEqual(s.habitDays(task.id), [day("2026-11-03")])
    s.undo()
    XCTAssertEqual(s.habitDays(task.id), [day("2026-11-10")])
    edit = TaskDraft(task, store: s)
    edit.rhythm = nil
    edit.save(in: s)
    XCTAssertNil(s.habit(task))
    s.undo()
    XCTAssertEqual(s.habit(task)?.rhythm, .after(6, .month))
    s.undo()
    XCTAssertTrue(s.data.habits.isEmpty)
    XCTAssertTrue(s.data.tasks.isEmpty)
  }

  func testNewTaskInAProjectCanRepeat() throws {
    let s = make("a")
    let p = Project(name: "Home", color: .green)
    s.data.projects = [p]
    func begin() throws -> UUID {
      let id = s.beginDraft(in: p.id, at: DropMark(item: .group(p.groups[0].id), edge: nil))
      let draft = TaskDraft(try XCTUnwrap(s.task(id)), detail: .habit, store: s)
      XCTAssertEqual(draft.rhythm, .after(1, .week))
      s.change(id) { _ = draft.save(in: s) }
      XCTAssertNotNil(s.habit(try XCTUnwrap(s.task(id))))
      XCTAssertEqual(try s.database?.load().habits, [], "Nothing is saved while typing")
      return id
    }
    _ = try begin()
    s.finishDraft("")
    XCTAssertTrue(s.data.habits.isEmpty, "Goes away with the empty task")
    let id = try begin()
    s.finishDraft("Clean")
    XCTAssertEqual(try s.database?.load().habits.map(\.taskID), [id])
    XCTAssertEqual(s.undoTitle, "Undo New Task")
    s.undo()
    XCTAssertTrue(s.data.habits.isEmpty)
    s.redo()
    XCTAssertEqual(s.habit(try XCTUnwrap(s.task(id)))?.rhythm, .after(1, .week))
  }

  // MARK: Where habits show up

  func testLowHealthNeedsAttention() throws {
    let s = make()
    let task = s.addTask("Checkup")
    s.setRhythm(task.id, .after(1, .year))
    let step = s.addTask("Bring papers", parentID: task.id)
    pass(60, s)
    XCTAssertTrue(s.attention.isEmpty, "Being untouched is normal for a habit")
    XCTAssertTrue(s.anytime.isEmpty)
    pass(310, s)
    XCTAssertEqual(s.attention.map(\.id), [task.id])
    XCTAssertTrue(s.overdue(try XCTUnwrap(s.task(task.id))))
    XCTAssertEqual(s.status(try XCTUnwrap(s.task(task.id))), "5 days late")
    s.update(task.id) { $0.start = instant + 3600 }
    XCTAssertTrue(s.attention.isEmpty, "It has a time")
    XCTAssertFalse(s.overdue(try XCTUnwrap(s.task(task.id))))
    pass(1, s)
    XCTAssertEqual(s.attention.map(\.id), [task.id], "That time passed")
    XCTAssertFalse(s.attention.contains { $0.id == step.id })
  }
  func testProjectWithAHabitCanBeFinished() throws {
    let s = make()
    let p = Project(name: "Move", color: .green)
    s.data.projects = [p]
    let habit = s.addTask("Water plants", projectID: p.id)
    s.setRhythm(habit.id, .after(3, .day))
    let tasks = ["Pack", "Paint"].map { s.addTask($0, projectID: p.id) }
    XCTAssertEqual(s.progress(p).total, 2)
    tasks.forEach(s.toggleDone)
    XCTAssertEqual(s.progress(p).done, 2)
    XCTAssertEqual(s.celebration?.milestone, .project)
    XCTAssertEqual(s.celebration?.tasks, 2)
  }
  func testTickedHabitStaysInItsListForAMoment() throws {
    let s = make()
    let task = s.addTask("Clean", start: instant + 3600)
    s.setRhythm(task.id, .after(1, .week))
    let linger = DoneLinger()
    linger.willToggle(task, at: 0)
    s.toggleDone(task)
    let rows = linger.rows(s.nextItems, store: s, make: AgendaItem.task)
    XCTAssertEqual(rows.map(\.start), [instant + 3600], "Still shown with its time")
  }
  func testSubtasksAndRemindersDoNotRepeat() {
    let s = make()
    let parent = s.addTask("Parent")
    let step = s.addTask("Step", parentID: parent.id)
    s.setRhythm(step.id, .standard)
    XCTAssertNil(s.habit(step))
    s.toggleDone(step)
    XCTAssertEqual(s.task(step.id)?.done, true)
  }

  // MARK: Data

  func testHabitsAreSavedAlsoInOlderFiles() throws {
    let a = make("a")
    let task = a.addTask("Clean")
    a.database?.close()
    // As written by a version without habits.
    let sql = try SQLite(folder.appending(path: "a.sqlite").path)
    try sql.run("DROP TABLE habit")
    try sql.run("DROP TABLE habit_entry")
    sql.close()

    let b = make("a")
    XCTAssertNil(b.storageError)
    XCTAssertEqual(b.data.tasks.map(\.id), [task.id])
    b.setRhythm(task.id, .after(2, .week))
    b.toggleDone(task)
    b.setRhythm(task.id, .on([1, 4]))
    XCTAssertNil(b.storageError)
    let (habits, log) = (b.data.habits, b.data.habitLog)
    b.database?.close()
    let c = make("a")
    XCTAssertEqual(c.data.habits, habits)
    XCTAssertEqual(c.data.habitLog, log)
    XCTAssertEqual(c.data.habits.first?.rhythm, .on([1, 4]))

    let format = DateFormat(.current)
    let copy = try Portable.decode(Portable.encode(c.data, format), format)
    XCTAssertEqual(copy.habits, habits)
    XCTAssertEqual(copy.habitLog, log)
    // Deleting the task and bringing it back restores both, too.
    c.delete(task)
    XCTAssertTrue(c.data.habits.isEmpty)
    XCTAssertTrue(c.data.habitLog.isEmpty)
    let deletion = try XCTUnwrap(c.database?.deletions().first)
    try c.restore(deletion)
    XCTAssertEqual(c.data.habits, habits)
    XCTAssertEqual(c.data.habitLog, log)
  }
  func testDevicesCountTheSameDayOnce() throws {
    let (a, b) = (make("a"), make("b"))
    func sync(_ from: Store, _ to: Store) throws {
      let records = try XCTUnwrap(from.database?.outgoing())
      to.receive(records)
      try from.database?.markSent(records)
    }
    let task = a.addTask("Clean")
    a.setRhythm(task.id, .after(1, .week))
    try sync(a, b)
    XCTAssertEqual(b.data.habits, a.data.habits)
    a.toggleDone(task)
    b.toggleDone(task)
    try sync(a, b)
    try sync(b, a)
    XCTAssertEqual(a.data.habitLog.count, 1)
    XCTAssertEqual(b.data.habitLog, a.data.habitLog)
    // Each device picks another kind of rhythm. The later one wins as a whole.
    instant += 60
    a.setRhythm(task.id, .after(3, .day))
    instant += 60
    b.setRhythm(task.id, .on([2]))
    try sync(a, b)
    try sync(b, a)
    XCTAssertEqual(a.data.habits.map(\.rhythm), [.on([2])])
    XCTAssertEqual(b.data.habits, a.data.habits)
  }
  func testUndoKeepsANewerRhythmFromAnotherDevice() throws {
    let (a, b) = (make("a"), make("b"))
    let task = a.addTask("Clean")
    a.setRhythm(task.id, .after(1, .week))
    a.undoable("Edit") { a.setRhythm(task.id, .after(1, .day)) }
    b.receive(try XCTUnwrap(a.database?.outgoing()))
    instant += 60
    b.setRhythm(task.id, .on([1]))
    a.receive(try XCTUnwrap(b.database?.outgoing()))
    a.undo()
    XCTAssertEqual(a.data.habits.map(\.rhythm), [.on([1])])
    a.redo()
    XCTAssertEqual(a.data.habits.map(\.rhythm), [.on([1])])
  }
  func testImportExplainsWhatIsWrong() {
    let format = DateFormat(.current)
    let id = UUID().uuidString
    func read(_ habit: String) throws -> Journal {
      let text = """
        {"format": "kronpal", "version": 1, "task": [{"id": "\(id)", "title": "Clean"}],
        "habit": [{"task_id": "\(id)", "since": "2026-12-01"\(habit)}]}
        """
      return try Portable.decode(Data(text.utf8), format)
    }
    XCTAssertEqual(
      try read(#", "every": 2, "unit": "week""#).habits.map(\.rhythm), [.after(2, .week)])
    XCTAssertEqual(try read(#", "weekdays": "mon, thu""#).habits.map(\.rhythm), [.on([1, 4])])
    for wrong in [
      "", #", "every": 2"#, #", "every": 0, "unit": "day""#, #", "every": 2, "unit": "hour""#,
      #", "weekdays": "mon,someday""#,
    ] { XCTAssertThrowsError(try read(wrong), wrong) }
  }
}
