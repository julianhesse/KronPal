import XCTest

@testable import KronPal

/// Several devices that exchange changes only when a test says so.
@MainActor final class DeviceTests: XCTestCase {
  private final class Device {
    var date: Date
    let store: Store
    let reminders = FakeCalendarService()
    init(_ file: URL, _ date: Date) {
      self.date = date
      var read: () -> Date = { date }
      store = Store(clock: AppClock { read() }, file: file, service: reminders)
      read = { [unowned self] in self.date }
    }
    var database: Database { store.database! }
    var rows: Rows { store.data.rows(database.format) }
  }
  private var folder = URL.temporaryDirectory
  private let start = Date(timeIntervalSince1970: 1_797_930_000)
  override func setUp() async throws {
    folder = .temporaryDirectory.appending(path: UUID().uuidString)
  }
  override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

  private func device(_ name: String, clock offset: Double = 0) -> Device {
    Device(folder.appending(path: "\(name)/kronpal.sqlite"), start + offset)
  }
  /// Goes through JSON, as a real transfer would.
  private func send(_ from: Device, to others: [Device]) throws {
    let records = try from.database.outgoing()
    let data = try JSONEncoder().encode(records)
    for other in others {
      other.store.receive(try JSONDecoder().decode([Record].self, from: data))
      XCTAssertNil(other.store.storageError)
      XCTAssertNil(other.store.errorMessage)
    }
    try from.database.markSent(records)
  }
  private func sync(_ devices: Device...) throws {
    for _ in 0..<2 {
      for device in devices { try send(device, to: devices.filter { $0 !== device }) }
    }
  }

  func testDifferentFieldsAreBothKept() throws {
    let (a, b) = (device("a"), device("b"))
    let project = Project(name: "Home", color: .blue)
    a.store.data.projects = [project]
    let task = a.store.addTask("Clean", projectID: project.id)
    try sync(a, b)
    XCTAssertEqual(a.rows, b.rows)
    a.store.rename(task, "Clean kitchen")
    b.store.update(task.id) { $0.start = self.start }
    b.store.data.projects[0].color = .red
    a.store.data.projects[0].name = "House"
    try sync(a, b)
    XCTAssertEqual(a.rows, b.rows)
    XCTAssertEqual(a.store.task(task.id)?.title, "Clean kitchen")
    XCTAssertEqual(a.store.task(task.id)?.start, start)
    XCTAssertEqual(a.store.data.projects[0].name, "House")
    XCTAssertEqual(a.store.data.projects[0].color, .red)
  }
  func testLaterChangeWinsDespiteWrongClock() throws {
    // This device lives in the past.
    let (a, b) = (device("a"), device("b", clock: -5 * 86400))
    let task = a.store.addTask("One")
    try sync(a, b)
    b.store.rename(task, "Two")
    try sync(a, b)
    XCTAssertEqual(a.store.task(task.id)?.title, "Two")
    a.date += 60
    b.date += 120
    a.store.rename(task, "Three")
    try sync(a, b)
    XCTAssertEqual(b.store.task(task.id)?.title, "Three")
  }
  func testArchivingElsewhereEndsTheTimerAndKeepsItsTime() throws {
    let (a, b) = (device("a"), device("b"))
    let project = Project(name: "Home", color: .blue)
    a.store.data.projects = [project]
    let task = a.store.addTask("Clean", projectID: project.id)
    try sync(a, b)
    a.store.start(task)
    b.store.archive(project.id)
    (a.date, b.date) = (a.date + 300, b.date + 300)
    try sync(a, b)
    for store in [a.store, b.store] {
      XCTAssertNotNil(store.project(project.id)?.archived)
      XCTAssertNil(store.data.session)
      XCTAssertEqual(store.invested(task.id), 300, accuracy: 0.01)
    }
    XCTAssertEqual(a.rows, b.rows)
  }
  func testUndoIntoAnArchivedGroupEndsTheTimer() throws {
    let (a, b) = (device("a"), device("b"))
    let project = Project(
      name: "Home", color: .blue, groups: [TaskGroup(name: "One"), TaskGroup(name: "Two")])
    a.store.data.projects = [project]
    let (one, two) = (project.groups[0].id, project.groups[1].id)
    let task = a.store.addTask("Clean", projectID: project.id, groupID: one)
    try sync(a, b)
    a.store.place(task.id, at: DropMark(item: .group(two), edge: nil))
    a.store.start(task)
    b.store.archive(one)
    (a.date, b.date) = (a.date + 300, b.date + 300)
    try sync(a, b)
    XCTAssertTrue(a.store.running)
    a.store.undo()
    XCTAssertEqual(a.store.task(task.id)?.groupID, one)
    XCTAssertNil(a.store.data.session)
    XCTAssertEqual(a.store.invested(task.id), 300, accuracy: 0.01)
    // Nothing that was open before can start or plan it now.
    a.store.start(task)
    XCTAssertNil(a.store.data.session)
    for item in [PlanDrag.task(task.id), .group(one)] {
      XCTAssertNil(a.store.plan(item, at: start))
    }
    XCTAssertNotNil(a.store.planLength(.group(two)))
  }
  func testNewTasksStayVisibleWhenTheirPlaceIsArchivedElsewhere() throws {
    let (a, b) = (device("a"), device("b"))
    let project = Project(
      name: "Home", color: .blue, groups: [TaskGroup(name: "One"), TaskGroup(name: "Two")])
    a.store.data.projects = [project]
    let moved = a.store.addTask("Moved")
    try sync(a, b)
    var new = TaskDraft(start: start)
    new.title = "New"
    (new.projectID, new.groupID) = (project.id, project.groups[0].id)
    var edit = TaskDraft(moved, store: a.store)
    edit.title = "Edited"
    (edit.projectID, edit.groupID) = (project.id, project.groups[0].id)
    let typed = a.store.beginDraft(
      in: project.id, at: DropMark(item: .group(project.groups[0].id), edge: nil))
    b.store.archive(project.groups[0].id)
    try sync(a, b)
    XCTAssertEqual(new.save(in: a.store)?.groupID, project.groups[1].id)
    edit.save(in: a.store)
    XCTAssertEqual(a.store.task(moved.id)?.title, "Edited")
    XCTAssertNil(a.store.task(moved.id)?.projectID)
    a.store.finishDraft("Typed")
    XCTAssertEqual(a.store.task(typed)?.groupID, project.groups[1].id)
    b.store.archive(project.id)
    try sync(a, b)
    XCTAssertNil(new.save(in: a.store)?.projectID)
  }
  func testDeletionWinsAndCanBeRestored() throws {
    let (a, b) = (device("a"), device("b"))
    let project = Project(name: "Home", color: .blue)
    a.store.data.projects = [project]
    let task = a.store.addTask("Clean", projectID: project.id)
    try sync(a, b)
    a.store.deleteProject(project.id)
    b.date += 60
    b.store.rename(task, "Clean kitchen")
    let late = b.store.addTask("Late", projectID: project.id)
    try sync(a, b)
    XCTAssertEqual(a.rows, b.rows)
    // Added without knowing about the deletion, so it is not lost.
    XCTAssertEqual(a.store.data.tasks.map(\.id), [late.id])
    XCTAssertNil(a.store.data.tasks[0].projectID)
    // Undoing the edit does not bring the task back.
    b.store.undo()
    b.store.undo()
    XCTAssertNil(b.store.task(task.id))
    b.store.redo()
    let deletion = try XCTUnwrap(b.database.deletions().first { $0.title == "Home" })
    try b.store.restore(deletion)
    try sync(a, b)
    XCTAssertEqual(a.rows, b.rows)
    XCTAssertEqual(a.store.task(task.id)?.title, "Clean kitchen")
    XCTAssertEqual(a.store.task(task.id)?.projectID, project.id)
  }
  func testTasksMovedIntoEachOtherStayVisible() throws {
    let (a, b) = (device("a"), device("b"))
    let x = a.store.addTask("X")
    let y = a.store.addTask("Y")
    try sync(a, b)
    a.store.update(x.id) { $0.parentID = y.id }
    b.store.update(y.id) { $0.parentID = x.id }
    try sync(a, b)
    XCTAssertEqual(a.rows, b.rows)
    XCTAssertEqual(a.store.data.tasks.filter { $0.parentID == nil }.count, 1)
  }

  func testUndoKeepsWhatOtherDevicesChangedSince() throws {
    let (a, b) = (device("a"), device("b"))
    let groups = ["A", "B", "C"].map { TaskGroup(name: $0) }
    let project = Project(name: "Home", color: .blue, groups: groups)
    a.store.data.projects = [project]
    let x = a.store.addTask("X", projectID: project.id)
    let y = a.store.addTask("Y", projectID: project.id, parentID: x.id)
    let block = a.store.reserve(project.id, start: start)
    // Undoing this would put them into each other.
    a.store.outdent(y)
    try sync(a, b)
    b.date += 60
    b.store.place(x.id, at: DropMark(item: .task(y.id), edge: nil))
    try sync(a, b)
    a.store.undo()
    XCTAssertNil(a.store.task(y.id)?.parentID)
    XCTAssertEqual(a.store.children(y.id).map(\.id), [x.id])

    a.store.rename(x, "Mine")
    a.store.updateBlock(block.id) { $0.duration = 90 }
    try sync(a, b)
    b.date += 60
    b.store.rename(x, "Theirs")
    b.store.updateBlock(block.id) { $0.duration = 120 }
    try sync(a, b)
    a.store.undo()
    a.store.undo()
    XCTAssertEqual(a.store.task(x.id)?.title, "Theirs")
    XCTAssertEqual(a.store.block(block.id)?.duration, 120)
    a.store.redo()
    a.store.redo()
    XCTAssertEqual(a.store.task(x.id)?.title, "Theirs")
    XCTAssertEqual(a.store.block(block.id)?.duration, 120)
    // Moved on to another group there.
    let z = a.store.addTask("Z", projectID: project.id, groupID: groups[0].id)
    a.store.undoable("Move") { a.store.update(z.id) { $0.groupID = groups[1].id } }
    a.store.updateBlock(block.id) { $0.duration = 30 }
    try sync(a, b)
    b.date += 60
    b.store.update(z.id) { $0.groupID = groups[2].id }
    b.store.updateBlock(block.id) { $0.groupID = groups[2].id }
    try sync(a, b)
    a.store.undo()
    a.store.undo()
    XCTAssertEqual(a.store.task(z.id)?.groupID, groups[2].id)
    XCTAssertEqual(a.store.block(block.id)?.groupID, groups[2].id)
    XCTAssertEqual(a.store.block(block.id)?.duration, 120, "Only the length is taken back")
    // A subtask stays with its task.
    let part = a.store.addTask("Part", parentID: z.id)
    a.store.undoable("Move") {
      a.store.assign(z, projectID: project.id, groupID: groups[0].id)
    }
    try sync(a, b)
    b.date += 60
    b.store.assign(z, projectID: project.id, groupID: groups[1].id)
    try sync(a, b)
    a.store.undo()
    XCTAssertEqual(a.store.task(z.id)?.groupID, groups[1].id)
    XCTAssertEqual(a.store.task(part.id)?.groupID, groups[1].id)
    // A new task that was edited there is not taken away again.
    let new = a.store.undoable("New Task") { a.store.addTask("New") }
    a.store.undo()
    XCTAssertNil(a.store.task(new.id))
    a.store.redo()
    try sync(a, b)
    b.date += 60
    b.store.rename(new, "Better")
    try sync(a, b)
    a.store.undo()
    XCTAssertEqual(a.store.task(new.id)?.title, "Better")
    // The group it was moved to is gone, and it was moved on.
    a.store.update(z.id) { $0.groupID = groups[0].id }
    a.store.undoable("Move") { a.store.update(z.id) { $0.groupID = groups[2].id } }
    a.store.data.projects[0].groups.removeLast()
    a.store.update(z.id) { $0.groupID = groups[1].id }
    a.store.undo()
    XCTAssertEqual(a.store.task(z.id)?.groupID, groups[1].id)
    try sync(a, b)
    // Both delete the time block and both bring it back.
    a.store.deleteBlock(block.id)
    b.store.deleteBlock(block.id)
    try sync(a, b)
    b.date += 60
    b.store.undo()
    try sync(a, b)
    a.store.undo()
    XCTAssertEqual(a.store.data.blocks.map(\.id), [block.id])
  }
  func testOtherChangesDoNotTouchARunningTimer() throws {
    let (a, b) = (device("a", clock: 0.00031), device("b"))
    a.store.start(a.store.addTask("Write"))
    b.store.addTask("Other")
    a.date += 30
    try send(b, to: [a])
    XCTAssertTrue(a.store.running)
    XCTAssertTrue(a.store.data.log.isEmpty)
  }
  func testDraftSurvivesIncomingChanges() throws {
    let (a, b) = (device("a"), device("b"))
    let project = Project(name: "Home", color: .blue)
    a.store.data.projects = [project]
    try sync(a, b)
    let draft = a.store.beginDraft(
      in: project.id, at: DropMark(item: .group(project.groups[0].id), edge: nil))
    b.store.addTask("Remote", projectID: project.id)
    try sync(a, b)
    XCTAssertNotNil(a.store.task(draft))
    XCTAssertNil(b.store.task(draft))
    a.store.finishDraft("Typed")
    try sync(a, b)
    XCTAssertEqual(Set(b.store.data.tasks.map(\.title)), ["Remote", "Typed"])
  }

  func testTimerMovesToAnotherDevice() throws {
    let (a, b) = (device("a"), device("b"))
    let write = a.store.addTask("Write")
    let read = a.store.addTask("Read")
    a.store.start(write)
    try sync(a, b)
    a.date += 1800
    b.date += 1800
    b.store.tick()
    // Running elsewhere is not a reason to ask whether the user was away.
    XCTAssertTrue(b.store.running)
    XCTAssertNil(b.store.awaySince)
    XCTAssertEqual(b.store.elapsed, 1800)
    b.store.quit()
    XCTAssertTrue(try b.database.outgoing().isEmpty)
    b.store.start(read)
    a.date += 500
    b.date += 500
    try sync(a, b)
    XCTAssertEqual(a.rows, b.rows)
    XCTAssertEqual(a.store.current?.id, read.id)
    // Both devices saw this half hour, but it counts once.
    XCTAssertEqual(a.store.invested(write.id), 1800)
    XCTAssertEqual(a.store.invested(read.id), 500)
  }
  func testAwayAnswerFromAnotherDevice() throws {
    let (a, b) = (device("a"), device("b"))
    let write = a.store.addTask("Write")
    a.store.start(write)
    a.date += 60
    a.store.tick()
    try sync(a, b)
    a.date += 3600
    b.date += 3660
    a.store.tick()
    XCTAssertNotNil(a.store.awaySince)
    try sync(a, b)
    XCTAssertNotNil(b.store.awaySince)
    b.store.resolveAway(worked: false)
    try sync(a, b)
    XCTAssertNil(a.store.awaySince)
    XCTAssertEqual(a.store.invested(write.id), 60)
    XCTAssertEqual(a.rows, b.rows)
  }
  func testOfflineTimerKeepsItsTime() throws {
    let (a, b) = (device("a"), device("b"))
    let write = a.store.addTask("Write")
    let read = a.store.addTask("Read")
    try sync(a, b)
    a.store.start(write)
    a.date += 300
    b.date += 300
    b.store.start(read)
    a.date += 60
    b.date += 60
    try sync(a, b)
    XCTAssertEqual(a.rows, b.rows)
    XCTAssertEqual(a.store.current?.id, read.id)
    XCTAssertEqual(b.store.invested(write.id), 300)
    // Finished on the other device while it runs here.
    a.date += 60
    b.date += 60
    a.store.toggleDone(read)
    try sync(a, b)
    XCTAssertNil(b.store.data.session)
    XCTAssertEqual(b.store.invested(read.id), 120)
    XCTAssertEqual(a.rows, b.rows)
  }

  func testTimeIsKeptWhenTaskIsFinishedElsewhere() throws {
    for isDeleted in [false, true] {
      let (a, b) = (device("a\(isDeleted)"), device("b\(isDeleted)"))
      let write = a.store.addTask("Write")
      try sync(a, b)
      a.store.start(write)
      for _ in 0..<30 {
        a.date += 60
        a.store.tick()
      }
      b.date += 1800
      if isDeleted { b.store.delete(write) } else { b.store.toggleDone(write) }
      try send(b, to: [a])
      XCTAssertNil(a.store.data.session)
      XCTAssertEqual(a.store.invested(write.id), 1800)
      try sync(a, b)
      XCTAssertEqual(b.store.invested(write.id), 1800)
      XCTAssertNil(b.store.data.session)
    }
  }
  func testOverlappingTimeCountsOnce() throws {
    let (a, b) = (device("a"), device("b"))
    let write = a.store.addTask("Write")
    a.store.start(write)
    try sync(a, b)
    func pass(_ minutes: Int) {
      for _ in 0..<minutes {
        a.date += 60
        a.store.tick()
      }
      b.date += Double(minutes) * 60
    }
    pass(30)
    a.store.pause()
    pass(1)
    a.store.resume()
    pass(29)
    a.store.pause()
    pass(10)
    b.store.toggleDone(write)
    try sync(a, b)
    XCTAssertEqual(a.store.invested(write.id), 4200, accuracy: 0.1)
    XCTAssertEqual(b.store.invested(write.id), 4200, accuracy: 0.1)
  }
  func testLongerObservationOfTheSameWorkCounts() throws {
    let (a, b) = (device("a"), device("b"))
    let write = a.store.addTask("Write")
    a.store.start(write)
    a.date += 60
    a.store.tick()
    b.date += 60
    try sync(a, b)
    // Paused on the other device while this one sleeps and later notices the gap.
    b.date += 240
    b.store.pause()
    a.date += 3600
    b.date += 3360
    a.store.tick()
    try sync(a, b)
    for device in [a, b] {
      XCTAssertEqual(device.store.invested(write.id), 300)
      XCTAssertNil(device.store.awaySince)
    }
    XCTAssertEqual(a.rows, b.rows)
    // A correction by importing still counts, also elsewhere.
    var fixed = a.store.data
    fixed.log[0].seconds = 100
    let file = folder.appending(path: "fixed.json")
    try Portable.encode(fixed, a.database.format).write(to: file)
    try a.store.importFile(file)
    try sync(a, b)
    XCTAssertEqual(a.store.invested(write.id), 100)
    XCTAssertEqual(b.store.invested(write.id), 100)
  }
  func testEditedTimeSurvivesSyncAndRestart() throws {
    let (a, b) = (device("a"), device("b"))
    let write = a.store.addTask("Write")
    a.store.start(write)
    a.date += 500
    a.store.pause()
    try sync(a, b)
    func edit(_ store: Store, minutes: Double) throws {
      var draft = TimeDraft(try XCTUnwrap(store.data.log.first))
      draft.setEnd(draft.start + minutes * 60, calendar: store.calendar)
      XCTAssertTrue(store.saveTime(draft))
    }
    func check(_ seconds: Double, line: UInt = #line) throws {
      try sync(a, b)
      XCTAssertEqual(a.rows, b.rows, line: line)
      for device in [a, b] {
        XCTAssertEqual(device.store.data.log.count, seconds > 0 ? 1 : 0, line: line)
        XCTAssertEqual(device.store.invested(write.id), seconds, line: line)
        XCTAssertEqual(device.store.elapsed, seconds, line: line)
      }
    }
    // Shorter also wins elsewhere, and so does taking back something longer.
    let length = 180 - a.store.data.log[0].start!.timeIntervalSince(
      a.store.calendar.dateInterval(of: .minute, for: a.store.data.log[0].start!)!.start)
    try edit(a.store, minutes: 3)
    try check(length)
    a.store.undo()
    try check(500)
    a.store.redo()
    try check(length)
    a.store.undo()
    a.store.deleteTime(a.store.data.log[0].id)
    try check(0)
    a.store.undo()
    try check(500)
    // The timer is still corrected after the app was closed.
    let file = a.database.url
    a.database.close()
    let again = Device(file, a.date)
    XCTAssertEqual(again.store.elapsed, 500)
    again.store.deleteTime(again.store.data.log[0].id)
    XCTAssertEqual(again.store.elapsed, 0)
    XCTAssertNil(again.store.storageError)
  }
  /// Changes the length of the newest entry.
  private func cut(_ device: Device, to seconds: Double) throws {
    var log = device.store.data.log
    let old = try XCTUnwrap(log.popLast())
    var new = old
    new.seconds = seconds
    new.edited = true
    XCTAssertTrue(device.store.replaceTime([old], with: [new]))
  }
  func testCorrectedTimeIsNotLoggedAgainElsewhere() throws {
    for isDeleted in [false, true] {
      for logsFirst in [false, true] {
        let name = "\(isDeleted)\(logsFirst)"
        let (a, b) = (device("a" + name), device("b" + name))
        let write = a.store.addTask("Write")
        a.store.start(write)
        try sync(a, b)
        a.date += 180
        b.date += 180
        b.store.pause()
        if isDeleted { b.store.deleteTime(b.store.data.log[0].id) } else { try cut(b, to: 60) }
        if logsFirst {
          // Does not know about the correction yet, and is later.
          a.date += 120
          a.store.pause()
        }
        try sync(a, b)
        try sync(a, b)
        XCTAssertEqual(a.rows, b.rows, name)
        for device in [a, b] {
          XCTAssertEqual(device.store.invested(write.id), isDeleted ? 0 : 60, name)
          XCTAssertEqual(try device.database.load().log.count, isDeleted ? 0 : 1, name)
        }
      }
    }
  }
  func testCorrectionElsewhereAlsoCorrectsTheCountdown() throws {
    let (a, b) = (device("a"), device("b"))
    let write = a.store.addTask("Write", estimate: 30)
    let read = a.store.addTask("Read")
    a.store.start(write)
    a.date += 580
    a.store.pause()
    try sync(a, b)
    b.date += 600
    b.store.deleteTime(b.store.data.log[0].id)
    try sync(a, b)
    XCTAssertEqual(a.store.elapsed, 0)
    XCTAssertEqual(b.store.elapsed, 0)
    b.store.undo()
    try sync(a, b)
    XCTAssertEqual(a.store.elapsed, 580)
    // Also one that was left for another task here.
    a.date += 600
    b.date += 600
    a.store.start(read)
    XCTAssertEqual(a.store.data.left[write.id]?.elapsed, 580)
    try sync(a, b)
    try cut(b, to: 500)
    try sync(a, b)
    a.store.start(write)
    XCTAssertEqual(a.store.elapsed, 500)
  }
  func testTimeInBetweenDoesNotCountWhenStopAndRestartArriveTogether() throws {
    for reopens in [true, false] {
      for endsAgain in [true, false] {
        let name = "\(reopens) \(endsAgain)"
        let (a, b) = (device("a \(name)"), device("b \(name)"))
        let write = a.store.addTask("Write")
        a.store.start(write)
        try sync(a, b)
        func toggle() throws { b.store.toggleDone(try XCTUnwrap(b.store.task(write.id))) }
        b.date += 120
        if reopens { try toggle() } else { b.store.pause() }
        b.date += 60
        if reopens { try toggle() } else { b.store.resume() }
        XCTAssertTrue(b.store.running)
        if endsAgain {
          b.date += 30
          b.store.complete()
        }
        a.date = b.date
        try sync(b, a)
        let total: Double = endsAgain ? 150 : 120
        for device in [a, b] {
          XCTAssertEqual(device.store.invested(write.id), total, accuracy: 0.1, name)
          XCTAssertEqual(device.store.running, !endsAgain, name)
          if !endsAgain { XCTAssertEqual(device.store.elapsed, 120, accuracy: 0.1, name) }
        }
      }
    }
  }
  func testCorrectingAnEarlierCountdownLeavesTheNewOneAlone() throws {
    let (a, b) = (device("a"), device("b"))
    let write = a.store.addTask("Write")
    a.store.start(write)
    a.date += 180
    a.store.pause()
    try sync(a, b)
    b.date += 200
    b.store.toggleDone(write)
    // As after a restart, so the finished countdown does not go on.
    b.store.finishedTimers = [:]
    b.store.toggleDone(try XCTUnwrap(b.store.task(write.id)))
    b.store.start(try XCTUnwrap(b.store.task(write.id)))
    b.date += 60
    a.date += 80
    b.store.pause()
    try sync(a, b)
    XCTAssertEqual(a.store.elapsed, 60)
    a.store.deleteTime(try XCTUnwrap(a.store.data.log.first { $0.seconds > 100 }).id)
    XCTAssertEqual(a.store.elapsed, 60)
    a.store.undo()
    XCTAssertEqual(a.store.elapsed, 60)
    XCTAssertEqual(a.store.invested(write.id), 240)
  }
  func testUndoDoesNotOverrideCorrectionsElsewhere() throws {
    let (a, b) = (device("a"), device("b"))
    let write = a.store.addTask("Write")
    let read = a.store.addTask("Read")
    a.date += 7200
    b.date += 7200
    func addTime(_ store: Store) {
      var draft = TimeDraft(now: store.now, calendar: store.calendar)
      draft.taskID = write.id
      XCTAssertTrue(store.saveTime(draft))
    }
    a.store.tick()
    addTime(a.store)
    try sync(a, b)
    b.store.deleteTime(b.store.data.log[0].id)
    try sync(a, b)
    a.store.undo()
    XCTAssertFalse(a.store.canRedo)
    a.store.redo()
    XCTAssertTrue(a.store.data.log.isEmpty)
    // Moved to another task elsewhere, which keeps its ID.
    addTime(a.store)
    try sync(a, b)
    let open = TimeDraft(a.store.data.log[0])
    var draft = TimeDraft(b.store.data.log[0])
    draft.taskID = read.id
    XCTAssertTrue(b.store.saveTime(draft))
    try sync(a, b)
    XCTAssertNotNil(open.problem(in: a.store), "It is no longer what was opened")
    a.store.undo()
    XCTAssertEqual(a.store.invested(read.id), 1800)
    XCTAssertEqual(a.store.data.log.count, 1)
  }
  func testRunningTimerFromBeforeCountdownsWereSaved() throws {
    let a = device("a")
    let write = a.store.addTask("Write")
    a.store.start(write)
    a.date += 120
    a.store.quit()
    a.database.close()
    let sql = try SQLite(a.database.url.path)
    try sql.run("ALTER TABLE time_entry DROP COLUMN countdown_id")
    try sql.run("ALTER TABLE time_entry DROP COLUMN edited")
    try sql.run("ALTER TABLE timer DROP COLUMN countdown_id")
    sql.close()
    let new = Device(a.database.url, a.date)
    XCTAssertNil(new.store.storageError)
    XCTAssertTrue(new.store.running)
    new.date += 60
    new.store.pause()
    XCTAssertEqual(new.store.elapsed, 180)
    XCTAssertEqual(new.store.invested(write.id), 180)
    // Nobody knows which time belongs to it, so it goes on as it is.
    new.store.deleteTime(new.store.data.log[0].id)
    XCTAssertEqual(new.store.elapsed, 180)
    XCTAssertEqual(try new.database.load().session?.elapsed, 180)
  }
  func testCountdownFollowsCorrectionsMadeMeanwhile() throws {
    for isDeleted in [false, true] {
      let (a, b) = (device("a\(isDeleted)"), device("b\(isDeleted)"))
      let write = a.store.addTask("Write")
      a.store.start(write)
      a.date += 180
      a.store.pause()
      a.date += 10
      a.store.resume()
      try sync(a, b)
      b.date += 200
      if isDeleted { b.store.deleteTime(b.store.data.log[0].id) } else { try cut(b, to: 60) }
      a.date += 120
      a.store.pause()
      for _ in 0..<2 {
        try sync(a, b)
        XCTAssertEqual(a.rows, b.rows)
        for device in [a, b] {
          XCTAssertEqual(device.store.elapsed, isDeleted ? 120 : 180)
          XCTAssertEqual(device.store.invested(write.id), isDeleted ? 120 : 180)
        }
      }
      // Each device deletes another entry.
      a.store.data.log.map(\.id).first.map(a.store.deleteTime)
      b.store.data.log.map(\.id).last.map(b.store.deleteTime)
      try sync(a, b)
      XCTAssertEqual(a.rows, b.rows)
      for device in [a, b] {
        XCTAssertEqual(device.store.elapsed, device.store.invested(write.id))
        if !isDeleted { XCTAssertEqual(device.store.elapsed, 0) }
      }
    }
  }
  func testCorrectingTimeDoesNotRestartATimerPausedElsewhere() throws {
    let (a, b) = (device("a"), device("b"))
    let write = a.store.addTask("Write")
    a.store.start(write)
    a.date += 180
    a.store.pause()
    a.date += 10
    a.store.resume()
    try sync(a, b)
    a.date += 120
    a.store.pause()
    b.date += 400
    b.store.deleteTime(b.store.data.log[0].id)
    try sync(a, b)
    a.date += 80
    b.date += 80
    for device in [a, b] {
      device.store.tick()
      XCTAssertFalse(device.store.running)
      XCTAssertEqual(device.store.elapsed, 120)
    }
    XCTAssertEqual(a.store.invested(write.id), 120)
  }
  func testEditingTimeDoesNotBringItBack() throws {
    let (a, b) = (device("a"), device("b"))
    let write = a.store.addTask("Write")
    a.store.start(write)
    a.date += 180
    a.store.pause()
    try sync(a, b)
    a.store.deleteTime(a.store.data.log[0].id)
    b.date += 300
    try cut(b, to: 45)
    b.date += 10
    try cut(b, to: 40)
    try sync(a, b)
    XCTAssertTrue(a.store.data.log.isEmpty)
    XCTAssertTrue(b.store.data.log.isEmpty)
    // Taking back the deletion does.
    a.date += 400
    a.store.undo()
    try sync(a, b)
    XCTAssertEqual(a.rows, b.rows)
    XCTAssertEqual(b.store.data.log.count, 1)
  }
  func testRedoLeavesTimeDeletedElsewhere() throws {
    let (a, b) = (device("a"), device("b"))
    let write = a.store.addTask("Write")
    a.date += 7200
    b.date += 7200
    a.store.tick()
    var draft = TimeDraft(now: a.store.now, calendar: a.store.calendar)
    draft.taskID = write.id
    a.store.saveTime(draft)
    try sync(a, b)
    a.store.undo()
    XCTAssertTrue(a.store.canRedo)
    b.date += 5
    b.store.deleteTime(b.store.data.log[0].id)
    try sync(a, b)
    XCTAssertFalse(a.store.canRedo)
    a.store.redo()
    try sync(a, b)
    XCTAssertTrue(a.store.data.log.isEmpty)
    XCTAssertTrue(b.store.data.log.isEmpty)
    // Taking back an own deletion still works after syncing.
    a.store.saveTime(draft)
    try sync(a, b)
    a.store.undo()
    try sync(a, b)
    a.store.redo()
    try sync(a, b)
    XCTAssertEqual(b.store.invested(write.id), 1800)
  }
  func testOverlapsEnteredByHandAreKept() throws {
    let a = device("a")
    let write = a.store.addTask("Write")
    a.date += 7200
    a.store.tick()
    for minutes in [30.0, 20] {
      var draft = TimeDraft(now: a.store.now, calendar: a.store.calendar)
      draft.taskID = write.id
      draft.setStart(draft.end - minutes * 60, calendar: a.store.calendar)
      XCTAssertTrue(a.store.saveTime(draft))
    }
    XCTAssertEqual(a.store.invested(write.id), 3000)
    a.store.data = try a.database.load()
    XCTAssertEqual(a.store.invested(write.id), 3000)
    XCTAssertEqual(a.store.data.log.map(\.seconds).sorted(), [1200, 1800])
  }
  func testLoggedTimeCanArriveBeforeTheTimer() throws {
    let (a, b) = (device("a"), device("b"))
    let write = a.store.addTask("Write")
    a.store.start(write)
    try sync(a, b)
    a.date += 60
    b.date += 60
    b.store.pause()
    let records = try b.database.outgoing()
    a.store.receive(records.filter { $0.table == "time_entry" })
    XCTAssertEqual(a.store.invested(write.id), 60)
    XCTAssertEqual(a.store.elapsed, 60)
    a.date += 30
    a.store.tick()
    XCTAssertEqual(a.store.elapsed, 90)
    a.store.pause()
    XCTAssertEqual(a.store.elapsed, 90)
    XCTAssertEqual(a.store.invested(write.id), 90)
    XCTAssertEqual(a.store.data.log.count, 1)
    let format = a.database.format
    XCTAssertNoThrow(try Portable.decode(Portable.encode(a.store.data, format), format))
    try sync(a, b)
    XCTAssertEqual(b.store.invested(write.id), 90)
    XCTAssertEqual(a.rows, b.rows)
  }
  func testSeveralEntriesCanArriveBeforeTheTimer() throws {
    let (a, b) = (device("a"), device("b"))
    let write = a.store.addTask("Write")
    a.store.start(write)
    try sync(a, b)
    b.date += 60
    b.store.checkpoint()
    b.date += 60
    b.store.pause()
    a.date += 120
    a.store.receive(try b.database.outgoing().filter { $0.table == "time_entry" })
    func check(_ seconds: Double, line: UInt = #line) {
      XCTAssertEqual(a.store.elapsed, seconds, line: line)
      XCTAssertEqual(a.store.invested(write.id), seconds, line: line)
    }
    check(120)
    a.date += 30
    a.store.tick()
    check(150)
    a.store.pause()
    check(150)
    a.store.data = try a.database.load()
    check(150)
    try sync(a, b)
    // They arrived in another order.
    for (table, rows) in a.rows {
      XCTAssertEqual(rows.sorted { $0.id < $1.id }, b.rows[table]?.sorted { $0.id < $1.id }, table)
    }
    XCTAssertEqual(b.store.elapsed, 150)
  }
  /// Everything in a row on one Mac, reopening the app in between.
  func testCountdownOnOneMac() throws {
    var a = device("a")
    let write = a.store.addTask("Write", estimate: 30)
    let read = a.store.addTask("Read")
    func reopen() {
      a.store.quit()
      a.database.close()
      a = Device(a.database.url, a.date)
      XCTAssertNil(a.store.storageError)
    }
    func check(_ seconds: Double, line: UInt = #line) {
      XCTAssertEqual(a.store.elapsed, seconds, line: line)
      XCTAssertEqual(a.store.invested(write.id), seconds, line: line)
    }
    a.store.start(write)
    a.date += 500
    reopen()
    check(500)
    XCTAssertTrue(a.store.running)
    a.date += 100
    a.store.pause()
    check(600)
    a.store.deleteTime(try XCTUnwrap(a.store.data.log.first { $0.seconds == 100 }).id)
    check(500)
    a.store.undo()
    check(600)
    a.store.redo()
    a.store.resume()
    a.date += 60
    a.store.start(read)
    a.date += 60
    reopen()
    a.store.start(write)
    a.date += 40
    a.store.pause()
    reopen()
    check(600)
  }
  func testDeletedReminderIsAlsoRemovedElsewhere() async throws {
    let (a, b) = (device("a"), device("b"))
    let project = Project(name: "Home", color: .blue)
    a.store.data.projects = [project]
    a.reminders.reminders = [WorkItem(title: "Milk", touched: start, reminderID: "milk")]
    await a.store.connect(.reminders)
    let milk = a.store.data.tasks[0]
    a.store.assign(milk, projectID: project.id, groupID: nil)
    try sync(a, b)
    a.store.assign(milk, projectID: nil, groupID: nil)
    a.reminders.reminders = []
    await a.store.refreshConnection()
    try sync(a, b)
    XCTAssertTrue(a.store.data.tasks.isEmpty)
    XCTAssertTrue(b.store.data.tasks.isEmpty)
    XCTAssertEqual(try b.database.deletions().map(\.title), ["Milk"])
  }
  func testTimerCanArriveBeforeItsTask() throws {
    let (a, b) = (device("a"), device("b"))
    let write = a.store.addTask("Write")
    let first = try a.database.outgoing()
    try a.database.markSent(first)
    a.store.start(write)
    let all = try a.database.outgoing()
    b.store.receive(all.filter { $0.table == "timer" })
    XCTAssertNil(b.store.data.session)
    b.store.addTask("Other")
    b.store.receive(first)
    XCTAssertEqual(b.store.current?.id, write.id)
    try sync(a, b)
    XCTAssertTrue(a.store.running)
  }
  func testOrderOfImportedRemindersConverges() async throws {
    let (a, b) = (device("a"), device("b"))
    let items = ["x", "y", "z"].map { WorkItem(title: $0, touched: start, reminderID: $0) }
    a.reminders.reminders = items
    b.reminders.reminders = [items[1], items[0], items[2]]
    for device in [a, b] { await device.store.connect(.reminders) }
    for task in a.store.data.tasks { a.store.update(task.id) { $0.estimate = 45 } }
    try sync(a, b)
    XCTAssertEqual(a.store.data.tasks.map(\.title), b.store.data.tasks.map(\.title))
  }
  func testGroupsRemovedOnBothDevices() throws {
    let (a, b) = (device("a"), device("b"))
    let project = Project(
      name: "Home", color: .blue, groups: [TaskGroup(name: "1"), TaskGroup(name: "2")])
    a.store.data.projects = [project]
    try sync(a, b)
    a.store.data.projects[0].groups.removeLast()
    b.store.data.projects[0].groups.removeFirst()
    try sync(a, b)
    XCTAssertEqual(a.store.data.projects[0].groups.map(\.name), ["Tasks"])
    a.store.data.projects[0].groups.append(TaskGroup(name: "New"))
    try sync(a, b)
    XCTAssertEqual(device("a").store.data.projects[0].groups.map(\.name), ["Tasks", "New"])
    XCTAssertEqual(a.rows, b.rows)
  }

  func testRemindersBecomeTheSameTask() async throws {
    let (a, b) = (device("a"), device("b"))
    let item = WorkItem(title: "Milk", touched: start, reminderID: "milk")
    for device in [a, b] {
      device.reminders.reminders = [item]
      await device.store.connect(.reminders)
      // Only a copy of Apple's data so far.
      XCTAssertFalse(try device.database.outgoing().contains { $0.table == "task" })
    }
    let id = a.store.data.tasks[0].id
    XCTAssertEqual(b.store.data.tasks[0].id, id)
    a.store.update(id) { $0.start = self.start }
    // Loading it again later on the other device does not undo the plan.
    b.date += 60
    await b.store.refreshConnection()
    try sync(a, b)
    XCTAssertEqual(b.store.data.tasks.map(\.start), [start])
    // A reminder that has not reached this device yet keeps its link.
    a.reminders.reminders.append(WorkItem(title: "Eggs", touched: start, reminderID: "eggs"))
    await a.store.refreshConnection()
    let eggs = try XCTUnwrap(a.store.data.tasks.last)
    a.store.start(eggs)
    a.store.pause()
    try sync(a, b)
    await b.store.refreshConnection()
    XCTAssertEqual(b.store.task(eggs.id)?.reminderID, "eggs")
    // Turning Reminders off here has no effect there.
    a.store.disconnect(.reminders)
    try sync(a, b)
    XCTAssertEqual(b.store.data.tasks.count, 2)
    b.store.delete(b.store.task(id)!)
    try sync(a, b)
    await a.store.connect(.reminders)
    XCTAssertNil(a.store.task(id))
  }
  func testOldReminderLinksAreReplaced() async throws {
    let a = device("a")
    let old = WorkItem(title: "Milk", start: start, touched: start, reminderID: "local-1")
    a.store.data.tasks = [old]
    a.store.data.log = [Entry(taskID: old.id, day: a.store.today, seconds: 60)]
    a.store.data.hiddenReminders = ["local-2"]
    a.store.data.sync.enabled = [.reminders]
    a.reminders.reminders = ["shared-1", "shared-2"].map {
      WorkItem(title: $0, touched: start, reminderID: $0)
    }
    a.reminders.localIDs = ["local-1": "shared-1", "local-2": "shared-2"]
    await a.store.refreshConnection()
    let id = WorkItem.id(reminder: "shared-1")
    XCTAssertEqual(a.store.data.tasks.map(\.id), [id])
    XCTAssertEqual(a.store.data.tasks[0].start, start)
    XCTAssertEqual(a.store.invested(id), 60)
    XCTAssertEqual(a.store.data.hiddenReminders, ["shared-2"])
    XCTAssertEqual(try a.database.deletions(), [])
    // Later only the link changes.
    a.reminders.reminders[0].reminderID = "server-1"
    a.reminders.localIDs["local-1"] = "server-1"
    await a.store.refreshConnection()
    XCTAssertEqual(a.store.data.tasks.map(\.id), [id])
    XCTAssertEqual(a.store.data.tasks[0].reminderID, "server-1")
    XCTAssertEqual(device("a").rows, a.rows)
  }

  /// Random edits on three devices that are rarely connected and disagree about the time.
  func testDevicesAlwaysAgreeInTheEnd() throws {
    for seed in 0..<15 {
      var random = Seeded(state: UInt64(seed + 1))
      let devices = (0..<3).map { device("\(seed)-\($0)", clock: [0, -7200, 90000][$0]) }
      var inbox: [[[Record]]] = [[], [], []]
      func collect(_ i: Int) throws {
        let records = try devices[i].database.outgoing()
        for other in 0..<3 where other != i && !records.isEmpty { inbox[other].append(records) }
        try devices[i].database.markSent(records)
      }
      for _ in 0..<60 {
        let i = Int.random(in: 0..<3, using: &random)
        let device = devices[i]
        device.date += Double.random(in: 0...700, using: &random)
        change(device.store, &random)
        if Int.random(in: 0..<4, using: &random) == 0 { try collect(i) }
        if Int.random(in: 0..<4, using: &random) == 0, !inbox[i].isEmpty {
          // Not in the order they were sent, and one of them twice.
          let n = Int.random(in: 0..<inbox[i].count, using: &random)
          let records = inbox[i].remove(at: n)
          device.store.receive(records)
          device.store.receive(records)
        }
      }
      for _ in 0..<6 {
        for i in 0..<3 { try collect(i) }
        for i in 0..<3 {
          inbox[i].forEach { devices[i].store.receive($0) }
          inbox[i] = []
        }
      }
      for (i, device) in devices.enumerated() {
        XCTAssertNil(device.store.storageError)
        XCTAssertNil(device.store.errorMessage)
        for table in Schema.tables {
          // Logged time has no order of its own.
          func sorted(_ rows: Rows) -> [Row] { rows[table.name]!.sorted { $0.id < $1.id } }
          let same =
            table.ordered
            ? device.rows[table.name] == devices[0].rows[table.name]
            : sorted(device.rows) == sorted(devices[0].rows)
          XCTAssertTrue(same, "\(table.name) differs with seed \(seed)")
        }
        let saved = self.device("\(seed)-\(i)")
        XCTAssertEqual(saved.rows["task"], device.rows["task"], "Seed \(seed) is not saved")
      }
    }
  }
  private func change(_ store: Store, _ random: inout Seeded) {
    let task = store.data.tasks.randomElement(using: &random)
    let project = store.data.projects.randomElement(using: &random)
    switch Int.random(in: 0..<16, using: &random) {
    case 0:
      store.data.projects.append(
        Project(name: "P", color: .blue, groups: [TaskGroup(name: "1"), TaskGroup(name: "2")]))
    case 1...3: store.addTask("T", projectID: project?.id, parentID: nil)
    case 4: store.addTask("S", parentID: task?.id)
    case 5: if let task { store.rename(task, "R\(Int.random(in: 0..<99, using: &random))") }
    case 6: if let task { store.delete(task) }
    case 7:
      if let project, Bool.random(using: &random) { store.deleteProject(project.id) }
    case 8: store.data.tasks.shuffle(using: &random)
    case 9: if let task { store.assign(task, projectID: project?.id, groupID: nil) }
    case 10: if let task { store.start(task) }
    case 11: if let task { store.toggleDone(task) }
    case 13, 14: store.toggleTimer()
    case 12: if Bool.random(using: &random) { store.undo() } else { store.redo() }
    default:
      if let other = store.data.tasks.randomElement(using: &random), let task {
        store.place(task.id, at: DropMark(item: .task(other.id), edge: nil))
      }
    }
  }
  private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
      state &+= 0x9e37_79b9_7f4a_7c15
      var z = state
      z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
      z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
      return z ^ (z >> 31)
    }
  }
}
