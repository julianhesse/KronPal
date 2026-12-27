import XCTest

@testable import KronPal

/// Notes, tags, importance, search and copies of tasks.
@MainActor final class TaskDetailTests: XCTestCase {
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
  private func make() -> Store { Store(service: FakeCalendarService()) }
  private func device(_ name: String) -> Device {
    Device(folder.appending(path: "\(name)/kronpal.sqlite"), start)
  }
  private func sync(_ a: Device, _ b: Device) throws {
    for (from, to) in [(a, b), (b, a), (a, b), (b, a)] {
      let records = try from.database.outgoing()
      let data = try JSONEncoder().encode(records)
      to.store.receive(try JSONDecoder().decode([Record].self, from: data))
      XCTAssertNil(to.store.storageError)
      XCTAssertNil(to.store.errorMessage)
      try from.database.markSent(records)
    }
    XCTAssertEqual(a.rows, b.rows)
  }

  // MARK: Tags

  func testTagNames() {
    XCTAssertEqual(Tag.split(" #Errands, waiting   for,,# ,\n,errands "), ["Errands", "waiting for", "errands"])
    XCTAssertEqual(Tag.tidy(["work", "Home", "Work", "#home", ""]), ["Home", "work"])
    XCTAssertEqual(Tag.split(String(repeating: "a", count: 80))[0].count, Tag.longest)
    // The same letter, once as one character and once with a separate accent.
    XCTAssertEqual(Tag.tidy(["Caf\u{e9}", "cafe\u{301}"]).count, 1)
    XCTAssertEqual(
      OwnedTag(taskID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, name: "\u{c9}").id,
      OwnedTag(taskID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, name: "e\u{301}").id)
  }
  func testTagSpellings() {
    for pair in [("Straße", "STRASSE"), ("ΣΟΦΟΣ", "σοφος"), ("σοφος", "σοφοσ"), ("Größe", "GRÖSSE")] {
      XCTAssertEqual(Tag.key(pair.0), Tag.key(pair.1))
    }
    // Another spelling is no new tag, so it does not bring back one that was removed since.
    XCTAssertEqual(Tag.change([], from: ["work"], to: ["Work"]), [])
    XCTAssertEqual(Tag.change(["work", "a"], from: ["work"], to: ["Work"]), ["a", "Work"])
    XCTAssertEqual(Tag.change(["WORK"], from: ["work"], to: ["Work"]), ["WORK"])
    XCTAssertEqual(Tag.change(["Work"], from: ["work"], to: []), [])
  }
  func testKnownSpellingWinsAndRenamingMerges() {
    let store = make()
    let (a, b) = (store.addTask("A"), store.addTask("B"))
    store.setTag("Work", on: a, true)
    store.setTag("work", on: b, true)
    XCTAssertEqual(store.task(b.id)?.tags, ["Work"])
    store.setTag("home", on: b, true)
    XCTAssertEqual(store.tags.map(\.name), ["home", "Work"])
    let touched = store.data.tasks.map(\.touched)
    store.renameTag("work", to: "Home")
    XCTAssertEqual(store.data.tasks.map(\.tags), [["Home"], ["Home"]])
    XCTAssertEqual(store.data.tasks.map(\.touched), touched)
    store.renameTag("home", to: " , ")
    XCTAssertEqual(store.tags.map(\.name), ["Home"], "A blank name changes nothing")
    store.undo()
    XCTAssertEqual(store.data.tasks.map(\.tags), [["Work"], ["home", "Work"]])
    store.renameTag("Work", to: nil)
    XCTAssertEqual(store.data.tasks.map(\.tags), [[], ["home"]])
  }
  func testUndoKeepsTagsAddedSince() {
    let store = make()
    let task = store.addTask("A")
    store.setTag("one", on: task, true)
    // Another device.
    store.data.tasks[0].tags = ["one", "two"]
    store.undo()
    XCTAssertEqual(store.data.tasks[0].tags, ["two"])
    store.redo()
    XCTAssertEqual(store.data.tasks[0].tags, ["one", "two"])
  }

  // MARK: Editing

  func testDraftSavesEverythingAsOneStep() {
    let store = make()
    let task = store.addTask("A")
    var draft = TaskDraft(task, store: store)
    draft.notes = "  Line one\nLine two\n"
    draft.newTag = "errands"
    draft.important = true
    draft.save(in: store)
    let saved = store.data.tasks[0]
    XCTAssertEqual(saved.notes, "Line one\nLine two")
    XCTAssertEqual(saved.tags, ["errands"])
    XCTAssertTrue(saved.important)
    store.undo()
    XCTAssertEqual(store.data.tasks[0].notes, "")
    XCTAssertEqual(store.data.tasks[0].tags, [])
    XCTAssertFalse(store.data.tasks[0].important)
  }
  func testDraftKeepsWhatChangedMeanwhile() {
    let store = make()
    store.addTask("A")
    store.data.tasks[0].notes = "Old \n"
    store.data.tasks[0].tags = ["one"]
    var draft = TaskDraft(store.data.tasks[0], store: store)
    draft.tags = ["one", "mine"]
    store.data.tasks[0].tags = ["theirs"]
    draft.save(in: store)
    XCTAssertEqual(store.data.tasks[0].tags, ["mine", "theirs"])
    XCTAssertEqual(store.data.tasks[0].notes, "Old \n")
    draft = TaskDraft(store.data.tasks[0], store: store)
    draft.notes = "Mine"
    store.data.tasks[0].notes = "Theirs"
    draft.save(in: store)
    XCTAssertEqual(store.data.tasks[0].notes, "Mine\n\nTheirs")
  }
  func testNotesWithoutATitleAreNotLost() {
    let store = make()
    var draft = TaskDraft(start: store.now)
    draft.notes = "\n Call the bank\nAsk for Emily"
    let task = draft.save(in: store)
    // Titles can be seen by AI apps that must not see notes.
    XCTAssertEqual(task?.title, "Untitled task")
    XCTAssertEqual(task?.notes, "Call the bank\nAsk for Emily")
    let project = Project(name: "P", color: .blue)
    store.data.projects = [project]
    let id = store.beginDraft(
      in: project.id, at: DropMark(item: .group(project.groups[0].id), edge: nil))
    store.change(id) { store.setNotes(id, from: "", to: "Long text") }
    XCTAssertTrue(store.finishDraft(""))
    XCTAssertEqual(store.task(id)?.title, "Untitled task")
  }
  func testUndoingANewTaskSparesNotesAddedSince() {
    let store = make()
    let task = store.undoable("New Task") { store.addTask("A") }
    store.data.tasks[0].notes = "From elsewhere"
    store.undo()
    XCTAssertNotNil(store.task(task.id))
  }
  func testSortingWhatWasFound() {
    let store = make()
    let (home, work) = (Project(name: "Home", color: .blue), Project(name: "Work", color: .blue))
    store.data.projects = [home, work]
    let old = store.addTask("Plan a", projectID: work.id, deadline: store.day(1))
    store.addTask("Plan b", projectID: home.id, start: store.day(0))
    store.update(store.addTask("Trip").id) { $0.notes = "plan" }
    store.addTask("Other")
    store.setImportant(old, true)
    func titles(_ order: TaskOrder) -> [String] {
      store.sections(store.found(TaskSearch(text: "plan"), by: order), by: order).map {
        $0.title + ": " + $0.tasks.map(\.title).joined(separator: ", ")
      }
    }
    XCTAssertEqual(titles(.match), [": Plan a, Plan b, Trip"])
    XCTAssertEqual(titles(.newest), [": Trip, Plan b, Plan a"])
    XCTAssertEqual(titles(.project), ["Home: Plan b", "Work: Plan a", "Inbox: Trip"])
    XCTAssertEqual(titles(.important), ["Important: Plan a", "Everything else: Trip, Plan b"])
    XCTAssertEqual(titles(.deadline), ["Tomorrow: Plan a", "No deadline: Trip, Plan b"])
    // Two projects of the same name stay apart, also as rows.
    store.data.projects[1].name = "Home"
    XCTAssertEqual(titles(.project).prefix(2), ["Home: Plan b", "Home: Plan a"])
    let lines = ListLine.lines(
      store.sections(store.found(TaskSearch(text: "plan"), by: .project), by: .project))
    XCTAssertEqual(Set(lines.map(\.id)).count, 6)
  }
  func testOnlySafeLinks() {
    let links = WorkItem.links(
      in: "See https://example.com/a and file:///etc/passwd, kronpal://x or me@example.com. "
        + "https://example.com/a again")
    XCTAssertEqual(links.map(\.absoluteString), ["https://example.com/a", "mailto:me@example.com"])
  }

  // MARK: Done and copies

  func testCompletionTime() async throws {
    let fake = FakeCalendarService()
    let store = Store(clock: AppClock { [start] in start }, service: fake)
    let task = store.addTask("A")
    store.toggleDone(task)
    XCTAssertEqual(store.data.tasks[0].completed, start)
    store.undo()
    XCTAssertNil(store.data.tasks[0].completed)
    store.redo()
    XCTAssertEqual(store.data.tasks[0].completed, start)
    store.toggleDone(task)
    XCTAssertNil(store.data.tasks[0].completed)
    fake.reminders = [WorkItem(title: "Milk", touched: start, reminderID: "m")]
    await store.connect(.reminders)
    fake.reminders[0].setDone(true, at: start - 60)
    await store.refreshConnection()
    XCTAssertEqual(store.data.tasks.last?.completed, start - 60)
    fake.reminders[0].setDone(false)
    await store.refreshConnection()
    XCTAssertNil(store.data.tasks.last?.completed)
  }
  func testUndoOfCompletionAfterLoadingAgain() throws {
    let a = device("a")
    a.date = start + 0.1234567
    let task = a.store.addTask("A")
    a.store.toggleDone(task)
    let id = UUID().uuidString
    a.store.receive([
      Record(
        table: "note", id: id, values: ["text": .text("Hi")],
        stamps: ["*": "2026-12-01T00:00:00.000Z-0000-000000000001"])
    ])
    XCTAssertEqual(a.store.data.notes.count, 1)
    XCTAssertTrue(a.store.data.tasks[0].done)
    a.store.undo()
    XCTAssertFalse(a.store.data.tasks[0].done)
    XCTAssertNil(a.store.data.tasks[0].completed)
  }
  func testReminderFinishedAgain() async {
    let fake = FakeCalendarService()
    let store = Store(clock: AppClock { [start] in start }, service: fake)
    fake.reminders = [WorkItem(title: "Milk", touched: start, reminderID: "m")]
    await store.connect(.reminders)
    fake.reminders[0].setDone(true, at: start - 86400)
    await store.refreshConnection()
    XCTAssertEqual(store.data.tasks.last?.completed, start - 86400)
    // Between two syncs it was opened and finished again.
    fake.reminders[0].setDone(true, at: start - 600)
    await store.refreshConnection()
    XCTAssertEqual(store.data.tasks.last?.completed, start - 600)
    // The same completion, as Reminders wrote it down.
    fake.reminders[0].setDone(true, at: start - 599)
    await store.refreshConnection()
    XCTAssertEqual(store.data.tasks.last?.completed, start - 600)
  }
  func testDuplicate() {
    let store = make()
    let task = store.addTask("A", estimate: 45, start: store.now, deadline: store.day(3))
    store.addTask("Other")
    let step = store.addTask("Step", parentID: task.id)
    store.toggleDone(step)
    store.data.tasks[0].notes = "N"
    store.data.tasks[0].tags = ["t"]
    store.data.tasks[0].reminderID = "r"
    store.setRhythm(task.id, .standard)
    let copy = store.duplicate(task)!
    XCTAssertEqual(store.data.tasks.map(\.title), ["A", "A", "Step", "Other", "Step"])
    XCTAssertEqual([copy.notes, copy.tags[0]], ["N", "t"])
    XCTAssertEqual(copy.estimate, 45)
    XCTAssertEqual(copy.deadline, store.day(3))
    XCTAssertNil(copy.start)
    XCTAssertNil(copy.reminderID)
    XCTAssertNil(store.habit(copy))
    XCTAssertEqual(store.children(copy.id).map(\.done), [false])
    XCTAssertEqual(store.children(task.id).map(\.id), [step.id])
    store.undo()
    XCTAssertEqual(store.data.tasks.count, 3)
  }

  // MARK: Finding and planning

  func testSearch() {
    let store = make()
    let project = Project(name: "Garden", color: .green)
    store.data.projects = [project]
    store.addTask("Buy seeds", projectID: project.id)
    store.addTask("Call Emily")
    store.addTask("Seeds list")
    store.data.tasks[0].tags = ["waiting for"]
    store.data.tasks[1].notes = "About the seeds, café at noon"
    func found(_ text: String, _ tag: String? = nil) -> [String] {
      store.found(TaskSearch(text: text, tag: tag)).map(\.title)
    }
    XCTAssertEqual(found("  "), [])
    XCTAssertEqual(found("seeds"), ["Seeds list", "Buy seeds", "Call Emily"])
    XCTAssertEqual(found("garden SEEDS"), ["Buy seeds"])
    XCTAssertEqual(found("cafe"), ["Call Emily"])
    XCTAssertEqual(found("#wait"), ["Buy seeds"])
    XCTAssertEqual(found("#seeds"), [])
    XCTAssertEqual(found("", "Waiting For"), ["Buy seeds"])
    XCTAssertEqual(found("emily", "waiting for"), [])
    XCTAssertEqual(found("inbox"), ["Seeds list", "Call Emily"])
    store.data.tasks[1].important = true
    XCTAssertEqual(found("seeds"), ["Seeds list", "Buy seeds", "Call Emily"], "The title counts more")
    XCTAssertEqual(found("inbox").first, "Call Emily")
    // Text is prepared only once, but has to follow every change.
    store.data.tasks[0].title = "Dig"
    XCTAssertEqual(found("seeds"), ["Seeds list", "Call Emily"])
    store.delete(store.data.tasks[1])
    XCTAssertEqual(found("seeds"), ["Seeds list"])
  }
  func testSearchIsFast() {
    let store = make()
    store.data.tasks = (0..<10_000).map {
      WorkItem(
        title: "Task \($0)", touched: start, notes: String(repeating: "Some words. ", count: 42),
        tags: ["one \($0 % 20)", "two"])
    }
    _ = store.found(TaskSearch(text: "warm up"))
    let begin = Date()
    // Far more than it takes, so that this only fails when it is slow in principle.
    for _ in 0..<10 { XCTAssertEqual(store.found(TaskSearch(text: "nothing")).count, 0) }
    for _ in 0..<10 { XCTAssertEqual(store.tags.count, 21) }
    XCTAssertLessThan(Date().timeIntervalSince(begin), 1)
  }
  func testImportantTasksComeFirstAndStay() {
    let store = Store.demo(over: true)
    let first = store.suggestion(on: store.today)!
    store.setImportant(first.task, true)
    let second = store.suggestion(on: store.today)
    XCTAssertNotNil(second)
    XCTAssertNotEqual(second?.task.id, first.task.id)
    for i in store.data.tasks.indices { store.data.tasks[i].important = true }
    XCTAssertEqual(store.suggestion(on: store.today)?.task.id, first.task.id, "Only a hint")
    let other = make()
    other.addTask("A")
    other.addTask("B")
    other.setImportant(other.data.tasks[0], true)
    let inbox = other.inbox
    XCTAssertEqual(
      other.inboxSections(inbox.roots, in: inbox, by: .important).map(\.title),
      ["Important", "Everything else"])
  }

  // MARK: Data

  func testUpgradesAnOlderDatabase() throws {
    let file = folder.appending(path: "a/kronpal.sqlite")
    let first = Store(file: file, service: FakeCalendarService())
    let task = first.addTask("Kept")
    let sql = try SQLite(file.path)
    for name in ["notes", "important", "completed_at"] {
      try sql.run("ALTER TABLE task DROP COLUMN \(name)")
    }
    try sql.run("DROP TABLE task_tag")
    try sql.run("PRAGMA user_version = 1")
    sql.close()
    let store = Store(file: file, service: FakeCalendarService())
    XCTAssertNil(store.storageError)
    XCTAssertEqual(store.data.tasks.map(\.title), ["Kept"])
    store.setTag("new", on: task, true)
    store.setNotes(task.id, from: "", to: "Text")
    store.toggleDone(task)
    let again = Store(file: file, service: FakeCalendarService()).data.tasks[0]
    XCTAssertEqual(again.tags, ["new"])
    XCTAssertEqual(again.notes, "Text")
    XCTAssertNotNil(again.completed)
    // The way back.
    let copy = try SQLite(file.deletingLastPathComponent().appending(path: "Backups/kronpal version 1.sqlite").path)
    XCTAssertEqual(try copy.run("PRAGMA user_version").first?["user_version"]?.int, 1)
    XCTAssertEqual(try copy.run("SELECT title FROM task").first?["title"], .text("Kept"))
    copy.close()
  }
  func testEachUpgradeKeepsItsOwnCopy() throws {
    let file = folder.appending(path: "a/kronpal.sqlite")
    let backups = file.deletingLastPathComponent().appending(path: "Backups")
    Store(file: file, service: FakeCalendarService()).addTask("Newer")
    // Left by an upgrade that did not finish.
    try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
    let old = backups.appending(path: "kronpal version 1.sqlite")
    try Data().write(to: old)
    // Of a copy that is gone, which SQLite would mix into a new one with this name.
    try Data("x".utf8).write(to: backups.appending(path: "kronpal version 1 (2).sqlite-wal"))
    let sql = try SQLite(file.path)
    try sql.run("PRAGMA user_version = 1")
    sql.close()
    XCTAssertNil(Store(file: file, service: FakeCalendarService()).storageError)
    XCTAssertEqual(try Data(contentsOf: old).count, 0)
    let copy = try SQLite(backups.appending(path: "kronpal version 1 (3).sqlite").path)
    XCTAssertEqual(try copy.run("SELECT title FROM task").first?["title"], .text("Newer"))
    copy.close()
    // Only an upgrade makes one.
    _ = Store(file: file, service: FakeCalendarService())
    let names = try FileManager.default.contentsOfDirectory(atPath: backups.path)
    XCTAssertEqual(names.count { $0.contains("version") && $0.hasSuffix(".sqlite") }, 2)
    XCTAssertFalse(names.contains { $0.contains(".new") })
  }
  func testDeletingAProjectSavesWhatIsBeingTyped() throws {
    let store = Store(file: folder.appending(path: "a.sqlite"), service: FakeCalendarService())
    let project = Project(name: "P", color: .blue)
    store.data.projects = [project]
    let task = store.addTask("A", projectID: project.id)
    store.editors[UUID()] = { store.setNotes(task.id, from: "", to: "Typed") }
    store.deleteProject(project.id)
    store.editors = [:]
    try store.restore(try XCTUnwrap(store.database?.deletions().first))
    XCTAssertEqual(store.task(task.id)?.notes, "Typed")
  }
  func testProjectStaysIfItsLastChangesCannotBeSaved() throws {
    let file = folder.appending(path: "a.sqlite")
    let store = Store(file: file, service: FakeCalendarService())
    let project = Project(name: "P", color: .blue)
    store.data.projects = [project]
    let task = store.addTask("A", projectID: project.id)
    store.start(task)
    store.editors[UUID()] = { store.setNotes(task.id, from: "", to: "Typed") }
    let other = try SQLite(file.path)
    try other.run("BEGIN IMMEDIATE")
    store.deleteProject(project.id)
    XCTAssertNotNil(store.storageError)
    XCTAssertNotNil(store.project(project.id))
    XCTAssertEqual(store.current?.id, task.id)
    try other.run("COMMIT")
    other.close()
    store.deleteProject(project.id)
    XCTAssertNil(store.storageError)
    XCTAssertNil(store.project(project.id))
    XCTAssertNil(store.current)
    store.editors = [:]
    try store.restore(try XCTUnwrap(store.database?.deletions().first))
    XCTAssertEqual(store.task(task.id)?.notes, "Typed")
  }
  func testReadsFilesFromBeforeTheDatabase() throws {
    var journal = Journal()
    journal.tasks = [WorkItem(title: "A", done: true, touched: start)]
    var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(journal)) as! [String: Any]
    var task = (json["tasks"] as! [[String: Any]])[0]
    for key in ["notes", "tags", "important", "completed"] { task[key] = nil }
    json["tasks"] = [task]
    let old = try JSONDecoder().decode(
      Journal.self, from: JSONSerialization.data(withJSONObject: json))
    XCTAssertEqual(old.tasks, journal.tasks)
  }
  func testBothDevicesKeepTheirTags() throws {
    let (a, b) = (device("a"), device("b"))
    let task = a.store.addTask("A")
    try sync(a, b)
    a.store.setTag("one", on: task, true)
    b.store.setTag("two", on: task, true)
    b.store.setTag("One", on: task, true)
    try sync(a, b)
    XCTAssertEqual(a.store.data.tasks[0].tags.map(Tag.key), ["one", "two"])
    a.date += 60
    a.store.setTag("two", on: task, false)
    try sync(a, b)
    XCTAssertEqual(b.store.data.tasks[0].tags.map(Tag.key), ["one"])
    b.date += 120
    b.store.setTag("two", on: task, true)
    try sync(a, b)
    XCTAssertEqual(a.store.data.tasks[0].tags.map(Tag.key), ["one", "two"])
  }
  func testNotesWrittenOnTwoDevicesAreBothKept() throws {
    for order in [true, false] {
      let (a, b) = (device("a\(order)"), device("b\(order)"))
      let id = a.store.addTask("A").id
      func notes(_ device: Device) -> String { device.store.task(id)!.notes }
      func write(_ device: Device, _ text: String, _ seconds: Double) {
        device.date += seconds
        device.store.setNotes(id, from: notes(device), to: text)
      }
      write(a, "First", 1)
      try sync(a, b)
      XCTAssertEqual(notes(b), "First")
      // One after the other: the new text replaces the old one.
      write(b, "Second", 2)
      write(b, "Third", 2)
      try order ? sync(a, b) : sync(b, a)
      XCTAssertEqual(notes(a), "Third")
      // At the same time.
      write(a, "From a", 10)
      write(b, "From b", 60)
      let old = try a.database.outgoing(all: true) + b.database.outgoing(all: true)
      try order ? sync(a, b) : sync(b, a)
      XCTAssertEqual(notes(a), "From b\n\nFrom a")
      // Receiving any of it again changes nothing.
      for device in [a, b] { device.store.receive(old + old.reversed()) }
      XCTAssertEqual(notes(a), "From b\n\nFrom a")
      XCTAssertEqual(notes(b), "From b\n\nFrom a")
      // Tidied up afterwards, the old parts do not come back.
      write(a, "Tidy", 120)
      try order ? sync(a, b) : sync(b, a)
      for device in [a, b] { device.store.receive(old) }
      XCTAssertEqual(notes(a), "Tidy")
      XCTAssertEqual(notes(b), "Tidy")
      // Emptied here, written there.
      write(a, "", 1)
      write(b, "Tidy and more", 1)
      try order ? sync(a, b) : sync(b, a)
      XCTAssertEqual(notes(a), "Tidy and more")
    }
  }
  func testOverlappingNotesAreKeptOnce() throws {
    let all = ["a", "b", "c"].map(device)
    let id = all[0].store.addTask("A").id
    func send(_ from: Int, _ to: Int) throws {
      all[to].store.receive(try all[from].database.outgoing(all: true))
    }
    try send(0, 1)
    try send(0, 2)
    let texts = ["Bring cake", "call", "do not call"]
    for (i, device) in all.enumerated() {
      device.date += Double(i)
      device.store.setNotes(id, from: "", to: texts[i])
    }
    // Both already contain the text of the first device when they meet.
    try send(0, 1)
    try send(0, 2)
    try send(1, 2)
    try send(2, 1)
    let notes = all.map { $0.store.task(id)!.notes }
    XCTAssertEqual(notes[1], notes[2])
    XCTAssertEqual(notes[1].components(separatedBy: "\n\n").sorted(), texts.sorted())
  }
  func testNotesFromThreeDevicesEndUpTheSame() throws {
    let all = ["a", "b", "c"].map(device)
    let id = all[0].store.addTask("A").id
    func send(_ from: Int, _ to: Int) throws {
      all[to].store.receive(try all[from].database.outgoing(all: true))
    }
    try send(0, 1)
    try send(0, 2)
    for (i, device) in all.enumerated() {
      device.date += Double(i)
      device.store.setNotes(id, from: "", to: "Text \(i)")
    }
    // Two of them combine different texts on their own before they meet.
    for (from, to) in [(0, 1), (2, 0), (1, 2), (2, 1), (1, 0), (0, 2), (0, 1)] { try send(from, to) }
    let notes = Set(all.map { $0.store.task(id)!.notes })
    XCTAssertEqual(notes.count, 1)
    for i in 0..<3 { XCTAssertTrue(notes.first!.contains("Text \(i)")) }
  }
  func testTaggingAReminderKeepsNotesFromElsewhere() async throws {
    for order in [true, false] {
      let (a, b) = (device("a\(order)"), device("b\(order)"))
      for device in [a, b] {
        device.reminders.reminders = [WorkItem(title: "Milk", touched: start, reminderID: "m")]
        await device.store.connect(.reminders)
      }
      a.store.setNotes(a.store.data.tasks[0].id, from: "", to: "Oat")
      b.date += 60
      b.store.setTag("shop", on: b.store.data.tasks[0], true)
      try order ? sync(a, b) : sync(b, a)
      XCTAssertEqual(a.store.data.tasks[0].notes, "Oat")
      XCTAssertEqual(a.store.data.tasks[0].tags, ["shop"])
    }
  }
  func testRemindersWithDetailsStay() async throws {
    let a = device("a")
    a.reminders.reminders = ["n", "t", "i", "plain"].map {
      WorkItem(title: $0, touched: start, reminderID: $0)
    }
    await a.store.connect(.reminders)
    a.store.setNotes(a.store.data.tasks[0].id, from: "", to: "Text")
    a.store.setTag("tag", on: a.store.data.tasks[1], true)
    a.store.setImportant(a.store.data.tasks[2], true)
    a.store.disconnect(.reminders)
    XCTAssertEqual(a.store.data.tasks.map(\.title), ["n", "t", "i"])
    XCTAssertEqual(try a.database.load().tasks.map(\.title), ["n", "t", "i"])
  }
  func testRestoringBringsTagsBack() throws {
    let a = device("a")
    let task = a.store.addTask("A")
    a.store.setTag("one", on: task, true)
    a.store.setTag("two", on: task, true)
    a.store.setTag("two", on: task, false)
    a.store.setNotes(task.id, from: "", to: "Text")
    a.date += 60
    a.store.delete(task)
    try a.store.restore(try a.database.deletions()[0])
    XCTAssertEqual(a.store.data.tasks[0].tags, ["one"])
    XCTAssertEqual(a.store.data.tasks[0].notes, "Text")
  }
  func testErasedTextStaysErased() throws {
    let (a, b) = (device("a"), device("b"))
    let task = a.store.addTask("Secret title")
    a.store.setTag("secret tag", on: task, true)
    a.store.setNotes(task.id, from: "", to: "Secret text")
    try sync(a, b)
    let old = try a.database.outgoing(all: true)
    b.date += 60
    b.store.setTag("secret late", on: task, true)
    let late = try b.database.outgoing()
    a.store.delete(task)
    a.date += 31 * 86400
    a.store.receive(old)
    a.store.receive(late)
    let text = String(decoding: try JSONEncoder().encode(a.database.outgoing(all: true)), as: UTF8.self)
    XCTAssertFalse(text.lowercased().contains("secret"))
  }
  func testOldTextIsErasedWhileTheAppKeepsRunning() throws {
    let a = device("a")
    let task = a.store.addTask("Secret title")
    a.store.setTag("secret tag", on: task, true)
    a.store.setNotes(task.id, from: "", to: "Secret text")
    a.store.delete(task)
    func text() throws -> String {
      String(decoding: try JSONEncoder().encode(a.database.outgoing(all: true)), as: UTF8.self)
        .lowercased()
    }
    a.date += 29 * 86400
    a.store.tick()
    XCTAssertTrue(try text().contains("secret"))
    a.date += 2 * 86400
    a.store.tick()
    XCTAssertFalse(try text().contains("secret"))
  }
  func testOldFilesWithLongTagsAreRejected() throws {
    let store = make()
    store.addTask("A")
    store.data.tasks[0].tags = [String(repeating: "x", count: 55)]
    let format = DateFormat(store.calendar)
    XCTAssertThrowsError(try Portable.decode(JSONEncoder().encode(store.data), format))
    store.data.tasks[0].tags = [String(repeating: "x", count: 50)]
    XCTAssertNoThrow(try Portable.decode(JSONEncoder().encode(store.data), format))
  }
  func testExportAndImport() throws {
    let format = DateFormat(.current)
    var journal = Journal()
    journal.tasks = [
      WorkItem(
        title: "A", done: true, completed: start, touched: start, notes: "One; two\n- [ ] three",
        tags: ["b", "a c"], important: true)
    ]
    let copy = try Portable.decode(try Portable.encode(journal, format), format)
    XCTAssertEqual(copy.tasks, journal.tasks)
    let files = try OpenFiles(journal: journal, calendar: .current).all()
    let text = String(decoding: files["inbox.md"]!, as: UTF8.self)
    XCTAssertTrue(text.contains("tags: a c, b"), text)
    XCTAssertTrue(text.contains("\n  > One; two\n  > - [ ] three\n"), text)
    journal.tasks[0].start = start
    let plan = String(
      decoding: try OpenFiles(journal: journal, calendar: .current).all()["plan.ics"]!, as: UTF8.self)
    XCTAssertTrue(plan.contains("DESCRIPTION:One\\; two\\n- [ ] three\r\nEND:VEVENT"), plan)
    // Version 1 can still be read, and problems are named.
    let id = UUID().uuidString
    func read(_ tags: String) throws -> Journal {
      try Portable.decode(
        Data(#"{"format":"kronpal","version":1,"task":[{"id":"\#(id)","title":"A"}],"task_tag":[\#(tags)]}"#.utf8),
        format)
    }
    XCTAssertEqual(try read("").tasks.map(\.title), ["A"])
    XCTAssertEqual(
      try read(#"{"task_id":"\#(id)","name":"x"},{"task_id":"\#(id)","name":"X"}"#).tasks[0].tags.count, 1)
    XCTAssertThrowsError(try read(#"{"task_id":"\#(UUID())","name":"x"}"#))
    XCTAssertThrowsError(try read(#"{"task_id":"\#(id)"}"#))
    XCTAssertThrowsError(try read(#"{"task_id":"\#(id)","name":" # "}"#))
    let long = String(repeating: "a", count: Tag.longest)
    XCTAssertEqual(try read(#"{"task_id":"\#(id)","name":"\#(long)"}"#).tasks[0].tags, [long])
    XCTAssertThrowsError(try read(#"{"task_id":"\#(id)","name":"\#(long)a"}"#))
  }
  func testImportKeepsOpenEditsInTheBackup() throws {
    let a = device("a")
    let task = a.store.addTask("A")
    let file = folder.appending(path: "import.json")
    try Portable.encode(Journal(), a.database.format).write(to: file)
    a.store.editors[UUID()] = { a.store.setNotes(task.id, from: "", to: "Still typing") }
    try a.store.importFile(file)
    let backup = try XCTUnwrap(a.store.backups.first { $0.lastPathComponent.contains("import") })
    XCTAssertTrue(try String(contentsOf: backup, encoding: .utf8).contains("Still typing"))
  }

  // MARK: AI access

  func testNotesArePrivateUnlessShared() throws {
    let store = Store.demo()
    store.data.assistant.enabled = true
    let tools = AssistantTools(store: store)
    func text(_ name: String, _ arguments: [String: Any]) throws -> String {
      let json = try tools.call(name, arguments)
      return String(decoding: try JSONSerialization.data(withJSONObject: json), as: UTF8.self)
    }
    var draft = TaskDraft(start: store.now)
    draft.notes = "topsecret"
    let task = try XCTUnwrap(draft.save(in: store))
    let schedule: [String: Any] = [
      "changes": [["task_id": task.id.uuidString, "start": "2026-12-24T14:00"]]
    ]
    let list = try text("list_tasks", ["include_notes": true, "limit": 500])
    XCTAssertTrue(list.contains("has_notes") && list.contains("does not share"))
    XCTAssertFalse(list.contains("topsecret"))
    XCTAssertFalse(try text("schedule_tasks", schedule).contains("topsecret"))
    XCTAssertFalse(try text("get_agenda", ["from": "2026-12-24"]).contains("topsecret"))
    XCTAssertEqual(try tools.call("list_tasks", ["search": "topsecret"])["total"] as? Int, 0)
    store.data.assistant.taskNotes = true
    XCTAssertEqual(try tools.call("list_tasks", ["search": "topsecret"])["total"] as? Int, 1)
    XCTAssertFalse(try text("list_tasks", ["limit": 500]).contains("topsecret"))
    XCTAssertFalse(try text("schedule_tasks", schedule).contains("topsecret"))
    XCTAssertTrue(try text("list_tasks", ["include_notes": true, "limit": 500]).contains("topsecret"))
  }
  func testAICreatesWithDetails() throws {
    let store = Store.demo()
    store.data.assistant.enabled = true
    let tools = AssistantTools(store: store)
    _ = try tools.call(
      "create_tasks",
      ["tasks": [["title": "New", "notes": "Text", "tags": ["#Reading", "x"], "important": true]]])
    let task = store.data.tasks.last!
    XCTAssertEqual(task.notes, "Text")
    XCTAssertEqual(task.tags, ["reading", "x"])
    XCTAssertTrue(task.important)
    XCTAssertEqual(
      (try tools.call("list_tasks", ["tag": "X"])["tasks"] as? [[String: Any]])?.count, 1)
    let count = store.data.tasks.count
    for tags in [["a,b"], [""], [String(repeating: "a", count: 51)]] {
      XCTAssertThrowsError(
        try tools.call("create_tasks", ["tasks": [["title": "T", "tags": tags]]]))
    }
    XCTAssertEqual(store.data.tasks.count, count)
    store.undo()
    XCTAssertEqual(store.data.tasks.count, count - 1)
    let project = store.data.projects[0]
    let id = store.beginDraft(
      in: project.id, at: DropMark(item: .group(project.groups[0].id), edge: nil))
    store.data.tasks[store.data.tasks.firstIndex { $0.id == id }!].tags = ["typing"]
    XCTAssertEqual(
      (try tools.call("list_projects", [:])["tags"] as? [String])?.contains("typing"), false)
  }
  func testOldAISettingsStayOn() throws {
    let old = Data(#"{"enabled":true,"eventNames":true}"#.utf8)
    let settings = try JSONDecoder().decode(AssistantSettings.self, from: old)
    XCTAssertTrue(settings.enabled && settings.eventNames)
    XCTAssertFalse(settings.taskNotes)
  }
}
