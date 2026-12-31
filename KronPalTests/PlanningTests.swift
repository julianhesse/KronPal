import XCTest

@testable import KronPal

@MainActor final class PlanningTests: XCTestCase {
  /// 22 December 2026, 9:00 in the morning.
  private var instant = Calendar.current.date(
    from: DateComponents(year: 2026, month: 12, day: 22, hour: 9))!
  private func make(_ file: URL? = nil) -> Store {
    Store(
      clock: AppClock { [unowned self] in self.instant }, file: file, service: FakeCalendarService())
  }
  private func project(_ store: Store) -> Project {
    let project = Project(
      name: "Job", color: .green, groups: ["Search", "Courses"].map { TaskGroup(name: $0) })
    store.data.projects.append(project)
    return project
  }

  func testShortPlanSkipsEmptyBlocksAndKeepsDepartureOrder() {
    let store = make()
    let owner = project(store)
    let task = store.addTask("Write", projectID: owner.id)
    store.reserve(owner.id, group: owner.groups[1].id, start: instant + 60)
    let block = store.reserve(owner.id, start: instant + 120)
    let later = Appointment(title: "Later", start: instant + 1800, duration: 30)
    let first = Appointment(title: "First", start: instant + 600, duration: 5)
    store.data.events = [
      later, Appointment(title: "Travel", start: instant + 600, duration: 20, kind: .travel),
      first, Appointment(title: "Break", start: instant + 30, duration: 5, kind: .rest),
    ]
    let late = store.addTask("Late", start: instant)
    XCTAssertEqual(store.eventSoon?.id, first.id)
    XCTAssertEqual(store.next?.id, first.id)
    XCTAssertEqual(store.nextItems(limit: 3).map(\.id), [first.id, late.id, block.id])
    XCTAssertEqual(store.nextItems.map(\.id), [first.id, late.id, block.id, later.id])
    XCTAssertEqual(store.openTasks(in: block, limit: 1), [task])
  }

  func testStepCountLooksOneLevelDown() {
    let s = make()
    let task = s.addTask("Trip")
    XCTAssertNil(s.stepCount(of: task))
    let train = s.addTask("Train", parentID: task.id)
    s.addTask("Hotel", parentID: task.id)
    s.addTask("Compare", parentID: train.id)
    XCTAssertEqual(s.stepCount(of: task), StepCount(done: 0, total: 2))
    XCTAssertNil(s.stepCount(of: train), "Only at the top level")
    s.toggleDone(train)
    XCTAssertEqual(s.stepCount(of: task)?.part, 0.5)
    s.toggleDone(task)
    XCTAssertNil(s.task(task.id).flatMap(s.stepCount))
  }

  func testFreeSlotAvoidsThePlan() {
    let s = make()
    s.data.events = [Appointment(title: "Call", start: instant, duration: 40)]
    s.addTask("Short gap ends", start: instant + 70 * 60)
    XCTAssertEqual(s.freeSlot(15), instant + 45 * 60)
    XCTAssertEqual(s.freeSlot(30), instant + 105 * 60, "Does not fit into the first gap")
    XCTAssertFalse(s.isFree(instant, 30))
    XCTAssertTrue(s.isFree(instant + 40 * 60, 30))
    let task = s.addTask("Moves", start: instant + 45 * 60)
    XCTAssertTrue(s.isFree(instant + 45 * 60, 15, except: task.id))
    // Nothing is left today, so tomorrow when work begins.
    instant = s.today + Double(s.data.closeMinute - 10) * 60
    s.tick()
    XCTAssertEqual(s.freeSlot(30), s.day(1) + Double(s.data.openMinute) * 60)
  }

  func testMovingToAnotherDayFindsAFreeTime() throws {
    let s = make()
    let open = s.day(1) + Double(s.data.openMinute) * 60
    let task = s.addTask("Write", estimate: 60, start: instant)
    s.moveToTomorrow(task)
    XCTAssertEqual(s.task(task.id)?.start, s.day(1) + 9 * 3600, "Free, so the same time")
    s.undo()
    s.data.events = [
      Appointment(title: "Call", start: s.day(1) + 9 * 3600, duration: 90),
      Appointment(title: "Holiday", start: s.day(1), duration: 1439, allDay: true),
    ]
    s.moveToTomorrow(task)
    XCTAssertEqual(s.task(task.id)?.start, s.day(1) + 10.5 * 3600, "The first gap is too short")
    s.undo()
    let short = s.addTask("Mail", estimate: 15, start: instant)
    s.moveToTomorrow(short)
    XCTAssertEqual(s.task(short.id)?.start, open)
    // A time outside the working hours was picked on purpose.
    let late = s.addTask("Read", estimate: 60, start: s.today + 21 * 3600)
    s.moveToTomorrow(late)
    XCTAssertEqual(s.task(late.id)?.start, s.day(1) + 21 * 3600)
    // A full day is no reason to refuse.
    s.data.events = [Appointment(title: "Trip", start: s.day(1), duration: 1440)]
    s.moveToTomorrow(task)
    XCTAssertEqual(s.task(task.id)?.start, s.day(1) + 9 * 3600)
  }

  func testSuggestionTargetsAFreeTime() throws {
    let s = make()
    s.addTask("Long", estimate: 480, start: instant - 1800)
    let task = s.addTask("Mail", estimate: 60, start: s.today + 17 * 3600)
    s.data.events = [Appointment(title: "Call", start: s.day(1) + 17 * 3600, duration: 30)]
    let move = try XCTUnwrap(s.suggestion(on: s.today))
    XCTAssertEqual(move.task.id, task.id)
    XCTAssertEqual(move.target, s.day(1) + Double(s.data.openMinute) * 60)
    s.move(move)
    XCTAssertEqual(s.task(task.id)?.start, move.target)
  }

  func testDroppingOnTheCalendar() throws {
    let s = make()
    let p = project(s)
    let task = s.addTask("Write", estimate: 45)
    s.plan(.task(task.id), at: instant + 3600)
    XCTAssertEqual(s.task(task.id)?.start, instant + 3600)
    XCTAssertEqual(s.task(task.id)?.minutes, 45)
    s.undo()
    XCTAssertNil(s.task(task.id)?.start)
    s.toggleDone(task)
    XCTAssertNil(s.plan(.task(task.id), at: instant))
    let id = try XCTUnwrap(s.plan(.group(p.groups[1].id), at: instant))
    XCTAssertEqual(s.block(id)?.projectID, p.id)
    XCTAssertEqual(s.block(id)?.groupID, p.groups[1].id)
    XCTAssertEqual(s.agenda(on: s.today).last?.label, "Courses")
    let whole = try XCTUnwrap(s.plan(.project(p.id), at: instant))
    XCTAssertNil(s.block(whole)?.groupID)
    XCTAssertEqual(PlanDrop.minute(at: 64 * 9.3, hour: 64), 555)
    XCTAssertEqual(PlanDrop.minute(at: 64 * 24, hour: 64), 1425)
  }

  func testDropShowsWhereItLands() throws {
    let s = make()
    let p = project(s)
    let task = s.addTask("Write", estimate: 45)
    let drag = BlockDrag()
    var landed: [UUID] = []
    let drop = PlanDrop(
      store: s, drag: drag, time: { $0.x < 0 ? nil : s.today + $0.y * 60 },
      finish: { landed.append($0) })
    PlanDrag.item = .task(task.id)
    drop.hover(CGPoint(x: 5, y: 600))
    XCTAssertEqual(
      drag.preview, .init(id: task.id, start: s.today + 36000, length: 45))
    XCTAssertNil(s.task(task.id)?.start, "Nothing changes before it is dropped")
    drop.hover(CGPoint(x: -1, y: 600))
    XCTAssertNil(drag.preview)
    XCTAssertTrue(drop.drop(at: CGPoint(x: 5, y: 615)))
    XCTAssertEqual(s.task(task.id)?.start, s.today + 36900)
    XCTAssertNil(PlanDrag.item)
    XCTAssertFalse(drop.drop(at: CGPoint(x: 5, y: 615)), "Nothing is dragged any more")
    PlanDrag.item = .project(p.id)
    drop.hover(CGPoint(x: 5, y: 600))
    XCTAssertEqual(drag.preview?.id, BlockDrag.newBlock)
    XCTAssertTrue(drop.drop(at: CGPoint(x: 5, y: 600)))
    XCTAssertEqual(landed, [task.id, try XCTUnwrap(s.data.blocks.first).id])
    XCTAssertNil(drag.planned)
  }

  func testTimeBlockOffersItsTasksInOrder() throws {
    let s = make()
    let p = project(s)
    let (search, courses) = (p.groups[0].id, p.groups[1].id)
    s.addTask("Course", projectID: p.id, groupID: courses)
    let first = s.addTask("Letter", projectID: p.id, groupID: search)
    let second = s.addTask("Portfolio", projectID: p.id, groupID: search)
    let step = s.addTask("Pictures", parentID: second.id)
    s.addTask("Planned", projectID: p.id, groupID: search, start: s.day(2))
    let later = s.addTask("Other", start: instant + 4 * 3600)
    let block = s.reserve(p.id, group: search, start: instant + 3600)
    XCTAssertEqual(s.openTasks(in: block).map(\.id), [first.id, second.id])
    XCTAssertEqual(s.nextItems.prefix(2).map(\.id), [block.id, later.id])
    XCTAssertEqual(s.nextTitle(try XCTUnwrap(s.next)), "Search")

    instant += 3600
    s.tick()
    XCTAssertEqual(s.nextTitle(try XCTUnwrap(s.next)), "Letter")
    XCTAssertEqual(s.nextTask?.id, first.id)
    s.start(first)
    XCTAssertEqual(s.nextTask?.id, second.id)
    s.complete()
    s.start(step)
    XCTAssertEqual(s.next?.id, later.id, "Its task is in focus already")
    s.pause()
    s.toggleDone(second)
    XCTAssertEqual(s.next?.id, later.id, "Nothing is left to do in it")
    s.toggleDone(second)
    instant += 3600
    s.tick()
    XCTAssertEqual(s.next?.id, later.id, "It is over")
    XCTAssertTrue(s.stillOpen.isEmpty, "Time that passed is not a late task")
  }

  func testTimeBlockRingsUntilWorkBegins() {
    let s = make()
    let p = project(s)
    let task = s.addTask("Letter", projectID: p.id)
    let block = s.reserve(p.id, group: p.groups[0].id, start: instant + 3600)
    s.checkAlarm()
    XCTAssertNil(s.alarm)
    instant += 3600
    s.tick()
    s.checkAlarm()
    XCTAssertEqual(s.alarm?.taskID, block.id)
    XCTAssertEqual(s.alarmName, "Search")
    XCTAssertEqual(s.alarmDetail, "10:00–11:00")
    s.start(task)
    XCTAssertNil(s.alarm)
    instant += 120
    s.pause()
    s.addTask("Second", projectID: p.id)
    s.checkAlarm()
    XCTAssertNil(s.alarm, "Work has begun")
  }

  func testStartingATimeBlockShowsItsTasks() {
    let s = make()
    let p = project(s)
    let group = p.groups[0].id
    let planned = s.addTask("Letter", projectID: p.id, groupID: group, start: instant + 7200)
    s.addTask("Course", projectID: p.id, groupID: p.groups[1].id)
    let block = s.reserve(p.id, group: group, start: instant + 600)
    s.start(s.addTask("Before"))
    instant += 600
    s.tick()
    s.addTask("Second", projectID: p.id, groupID: group)
    s.checkAlarm()
    XCTAssertEqual(s.alarm?.taskID, block.id)
    s.startAlarm()
    s.checkAlarm()
    XCTAssertNil(s.alarm, "Opening it is an answer")
    XCTAssertEqual(s.screen, .focus)
    XCTAssertTrue(s.choosing)
    XCTAssertEqual(s.current?.title, "Before", "Goes on until something is picked")
    let lists = s.focusLists(in: s.currentPlace)
    XCTAssertEqual(lists.map { $0.tasks.map(\.title) }, [["Letter", "Second"]])
    s.start(planned)
    XCTAssertFalse(s.choosing)
    s.complete()
    XCTAssertEqual(s.currentPlace, FocusPlace(projectID: p.id, groupID: group))
    s.start(planned)
    XCTAssertNil(s.current, "Done")
  }

  func testFocusOffersThePlaceThatFits() {
    let s = make()
    let p = project(s)
    XCTAssertEqual(s.currentPlace, FocusPlace())
    let task = s.addTask("Course", projectID: p.id, groupID: p.groups[1].id)
    XCTAssertEqual(s.currentPlace, FocusPlace(projectID: p.id), "The inbox is empty")
    let loose = s.addTask("Loose")
    XCTAssertEqual(s.currentPlace, FocusPlace())
    s.start(task)
    XCTAssertEqual(s.currentPlace, FocusPlace(projectID: p.id))
    s.start(loose)
    XCTAssertEqual(s.currentPlace, FocusPlace())
    s.focusPlace = FocusPlace(projectID: p.id, groupID: UUID())
    XCTAssertEqual(s.currentPlace, FocusPlace(projectID: p.id), "The group is gone")
    s.complete()
    s.leaveFocus()
    XCTAssertNil(s.focusPlace)
  }

  func testTimeOptions() {
    let s = make()
    let p = project(s)
    s.data.events = [Appointment(title: "Call", start: instant, duration: 60)]
    func options(_ minutes: Int, _ group: Int? = nil) -> [[TimeOption]] {
      s.timeOptions(
        minutes, project: group.map { _ in p.id }, group: group.map { p.groups[$0].id }
      ).map(\.options)
    }
    let free = options(30)
    XCTAssertEqual(free.map(\.count), [4, 4, 6])
    XCTAssertEqual(free[0].first?.start, instant + 3600)
    XCTAssertEqual(free[1].first?.start, s.day(1) + Double(s.data.openMinute) * 60)
    XCTAssertEqual(free[2].first?.start, s.day(2) + Double(s.data.openMinute) * 60)
    XCTAssertTrue(free.joined().allSatisfy { s.isFree($0.start, 30) })
    XCTAssertEqual(free.joined().map(\.start), free.joined().map(\.start).sorted())
    // Time set aside for the project comes first, after what is planned in it.
    let block = s.reserve(p.id, group: p.groups[0].id, start: s.day(1) + 10 * 3600)
    s.addTask("Inside", estimate: 15, start: block.start)
    XCTAssertEqual(options(30, 0)[1].first, TimeOption(start: block.start + 900, block: "Search"))
    XCTAssertNil(options(30, 1)[1].first?.block)
    XCTAssertNil(options(60, 0)[1].first?.block, "Too long")
    instant = s.today + Double(s.data.closeMinute) * 60
    s.tick()
    XCTAssertEqual(options(30)[0], [])
  }

  func testTasksInATimeBlockCountOnce() throws {
    let s = make()
    let p = project(s)
    let block = s.reserve(p.id, start: instant)
    s.updateBlock(block.id) { $0.duration = 480 }
    let inside = s.addTask("Inside", projectID: p.id, estimate: 60, start: instant + 3600)
    XCTAssertEqual(s.capacity(on: s.today).minutes, 480)
    XCTAssertFalse(s.capacity(on: s.today).over)
    let half = s.addTask("Half", estimate: 60, start: instant + 450 * 60)
    XCTAssertEqual(s.capacity(on: s.today).minutes, 510)
    let move = try XCTUnwrap(s.suggestion(on: s.today))
    XCTAssertEqual(move.task.id, half.id, "Moving \(inside.title) would not free any time")
    XCTAssertEqual(move.relief, 30)
  }

  func testTimeBlockChangesCanBeUndone() {
    let s = make()
    let p = project(s)
    let block = s.reserve(p.id, group: p.groups[1].id, start: instant)
    s.updateBlock(block.id, as: "Move") { $0.start += 3600 }
    s.updateBlock(block.id) { _ in }
    XCTAssertEqual(s.undoTitle, "Undo Move")
    s.undo()
    XCTAssertEqual(s.data.blocks, [block])
    s.deleteBlock(block.id)
    XCTAssertTrue(s.data.blocks.isEmpty)
    // Its group is gone by the time it comes back.
    ProjectDraft(.remove(p.groups[1]), store: s).apply(to: p, store: s)
    s.undo()
    XCTAssertEqual(s.data.blocks.first?.groupID, p.groups[0].id)
    s.undo()
    XCTAssertTrue(s.data.blocks.isEmpty)
    s.redo()
    XCTAssertEqual(s.data.blocks.count, 1)
    s.deleteProject(p.id)
    XCTAssertTrue(s.data.blocks.isEmpty)
  }

  func testTimeBlocksAreSavedAlsoInOlderFiles() throws {
    let folder = try temporaryFolder()
    let file = folder.appending(path: "kronpal.sqlite")
    let a = make(file)
    let p = project(a)
    a.database?.close()
    // As written by a version without time blocks.
    let sql = try SQLite(file.path)
    try sql.run("DROP TABLE time_block")
    sql.close()

    let b = make(file)
    XCTAssertNil(b.storageError)
    XCTAssertEqual(b.data.projects.map(\.id), [p.id])
    let block = b.reserve(p.id, group: p.groups[0].id, start: instant)
    XCTAssertNil(b.storageError)
    b.database?.close()
    let c = make(file)
    XCTAssertEqual(c.data.blocks, [block])

    let format = DateFormat(.current)
    XCTAssertEqual(try Portable.decode(Portable.encode(c.data, format), format).blocks, [block])
    // Deleting the project and bringing it back restores its time, too.
    c.deleteProject(p.id)
    let deletion = try XCTUnwrap(c.database?.deletions().first)
    try c.database?.restore(deletion)
    XCTAssertEqual(try c.database?.load().blocks, [block])
  }
}
