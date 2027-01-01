import XCTest

@testable import KronPal

@MainActor final class DatabaseTests: XCTestCase {
  private var folder = URL.temporaryDirectory
  override func setUp() async throws { folder = try temporaryFolder() }

  private var file: URL { folder.appending(path: "kronpal.sqlite") }
  private var legacy: URL { folder.appending(path: "journal.json") }
  private func open(calendar: Calendar = .current) -> Store {
    Store(calendar: calendar, file: file, legacy: legacy, service: FakeCalendarService())
  }
  private func full() -> Journal {
    var journal = Store.demo().data
    journal.openMinute = 480
    journal.sounds = false
    journal.reminderInterval = 25
    journal.alarmSound = .sail
    journal.alarmRepeat = nil
    journal.autoPip = false
    journal.dismissed = [Calendar.current.startOfDay(for: Date())]
    journal.hiddenReminders = ["hidden"]
    journal.sync.excluded = ["work"]
    journal.assistant.enabled = true
    journal.blocks = [
      TimeBlock(
        projectID: journal.projects[0].id, groupID: journal.projects[0].groups[1].id,
        start: journal.events[0].start, duration: 90)
    ]
    journal.dragScrollSpeed = 1.5
    journal.tasks[3].duration = 45
    journal.tasks[4].reminderID = "apple"
    journal.events.append(
      Appointment(title: "Apple", start: Date(), duration: 30, externalID: "x", calendarID: "home"))
    return journal
  }

  func testOldFileIsConvertedCompletely() throws {
    let journal = full()
    try JSONEncoder().encode(journal).write(to: legacy)
    let before = try Data(contentsOf: legacy)
    let format = DateFormat(.current)
    let loaded = try Database(file, legacy: legacy).load()
    let (rows, expected) = (loaded.rows(format), journal.rows(format))
    for table in Schema.tables { XCTAssertEqual(rows[table.name], expected[table.name]) }
    XCTAssertEqual(loaded.sync, journal.sync)
    XCTAssertEqual(loaded.assistant, journal.assistant)
    XCTAssertEqual(loaded.dragScrollSpeed, 1.5)
    XCTAssertEqual(loaded.events.map(\.title), journal.events.map(\.title))
    XCTAssertEqual(try Data(contentsOf: legacy), before)
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path + ".new"))
    // Only converted once. Later the database counts.
    let store = open()
    XCTAssertNil(store.storageError)
    store.data.tasks = []
    XCTAssertTrue(open().data.tasks.isEmpty)
  }
  func testLegacyImportRejectsRepeatedIDsBeforeReplacingAnything() throws {
    let store = open()
    store.addTask("Keep")
    var journal = full()
    journal.notes = [Note(text: "Note")]
    journal.log = [Entry(taskID: UUID(), day: store.today, seconds: 60)]
    let duplicates: [(inout Journal) -> Void] = [
      { $0.projects.append($0.projects[0]) }, { $0.tasks.append($0.tasks[0]) },
      { $0.notes.append($0.notes[0]) }, { $0.events.append($0.events[0]) },
      { $0.blocks.append($0.blocks[0]) }, { $0.log.append($0.log[0]) },
      { $0.projects[1].groups.append($0.projects[0].groups[0]) },
    ]
    for duplicate in duplicates {
      var copy = journal
      duplicate(&copy)
      try JSONEncoder().encode(copy).write(to: legacy)
      XCTAssertThrowsError(try store.importFile(legacy)) {
        XCTAssertTrue($0.localizedDescription.contains("used twice"))
      }
    }
    XCTAssertTrue(store.backups.isEmpty)
    XCTAssertEqual(open().data.tasks.map(\.title), ["Keep"])
  }
  func testAutomaticConversionKeepsBothRecordsWithTheSameID() throws {
    var journal = full()
    journal.tasks.append(journal.tasks[0])
    let group = journal.projects[0].groups[0]
    journal.projects[1].groups.append(group)
    journal.tasks.append(WorkItem(title: "Second", projectID: journal.projects[1].id,
      groupID: group.id, touched: Date()))
    try JSONEncoder().encode(journal).write(to: legacy)
    XCTAssertNil(open().storageError)
    let copy = open().data
    XCTAssertEqual(Set(copy.tasks.map(\.id)).count, journal.tasks.count)
    let groups = copy.projects.flatMap(\.groups)
    XCTAssertEqual(Set(groups.map(\.id)).count, journal.projects.flatMap(\.groups).count)
    let second = try XCTUnwrap(copy.tasks.first { $0.title == "Second" })
    XCTAssertNotEqual(second.groupID, group.id)
    XCTAssertEqual(second.groupID, copy.projects[1].groups.last?.id)
  }
  func testOddOldFilesAreConverted() throws {
    var journal = full()
    journal.tasks[5].duration = 0
    journal.tasks[6].estimate = 0
    journal.tasks[7].parentID = UUID()
    journal.projects[1].groups = []
    journal.openMinute = 1200
    let done = try XCTUnwrap(journal.tasks.first(where: \.done))
    journal.session = Session(taskID: done.id, planned: 60)
    // The same day, seen from two time zones.
    let day = Calendar.current.startOfDay(for: Date())
    journal.dismissed = [day, day.addingTimeInterval(3600)]
    try JSONEncoder().encode(journal).write(to: legacy)
    let store = open()
    XCTAssertNil(store.storageError)
    XCTAssertEqual(store.data.tasks.count, journal.tasks.count)
    XCTAssertEqual(store.data.log.count, journal.log.count)
    XCTAssertEqual(store.data.dismissed, [day])
    XCTAssertNil(store.data.session)
  }

  func testSettingsSurviveAndOlderFilesGetDefaults() throws {
    func json(_ journal: Journal) throws -> [String: Any] {
      try JSONSerialization.jsonObject(with: JSONEncoder().encode(journal)) as! [String: Any]
    }
    func read(_ json: [String: Any]) throws -> Journal {
      try JSONDecoder().decode(Journal.self, from: JSONSerialization.data(withJSONObject: json))
    }
    var journal = Journal()
    journal.sounds = false
    journal.soundStyle = try XCTUnwrap(SoundStyle.allCases.last)
    journal.reminderInterval = 25
    journal.reminderSound = try XCTUnwrap(ReminderSound.allCases.last)
    journal.alarmSound = .prism
    journal.autoPip = false
    journal.notifications = true
    journal.notifyTasks = false
    journal.notifyDeadlines = false
    journal.inboxOrder = .deadline
    journal.searchOrder = .project
    journal.doneOrder = .name
    let format = DateFormat(.current)
    for delay in [nil, 300] {
      journal.alarmRepeat = delay
      journal.notifyEvents = delay == nil ? nil : 0
      XCTAssertEqual(Journal(journal.rows(format), format), journal)
    }
    // Newer than the files read below.
    (journal.notifications, journal.notifyTasks, journal.notifyDeadlines) = (false, true, true)
    journal.notifyEvents = 10
    // Kept by each device for itself.
    journal.dragScrollSpeed = 1.75
    journal.sync.excluded = ["work"]
    journal.sync.colors = ["home": .red]
    journal.inboxOrder = .newest
    journal.searchOrder = .match
    journal.doneOrder = .latest
    XCTAssertEqual(try read(json(journal)), journal)

    var old = try json(journal)
    for key in [
      "sounds", "soundStyle", "reminderInterval", "reminderSound", "alarms", "alarmSounds",
      "alarmSound", "alarmRepeat", "autoPip", "dragScrollSpeed", "assistant", "sync",
    ] { old[key] = nil }
    // One switch for both of Apple's apps.
    old["syncEnabled"] = true
    var expected = Journal()
    expected.sync.enabled = [.calendar, .reminders]
    XCTAssertEqual(try read(old), expected)
    old["soundStyle"] = "from the future"
    XCTAssertEqual(try read(old).soundStyle, .marimba)
    // Closing at midnight has no time of day.
    var rows = journal.rows(format)
    for i in rows["setting"]!.indices where rows["setting"]![i].id == "close_minute" {
      rows["setting"]![i].values["value"] = .text("1440")
    }
    let late = Store(data: Journal(rows, format), service: FakeCalendarService())
    XCTAssertEqual(late.data.closeMinute, 1439)
    XCTAssertFalse(late.free(on: late.day(1)).isEmpty)
  }
  func testQuitRetriesOnlyUnsavedWork() throws {
    let store = open()
    let sql = try SQLite(file.path)
    try sql.run("CREATE TRIGGER fail BEFORE INSERT ON task BEGIN SELECT RAISE(ABORT, 'Full'); END")
    store.addTask("Keep")
    XCTAssertFalse(store.quit())
    try sql.run("DROP TRIGGER fail")
    XCTAssertTrue(store.quit())
    XCTAssertEqual(open().data.tasks.map(\.title), ["Keep"])
  }

  func testQuitAfterFailedLoadOffersTheEditsForExport() throws {
    try Data("broken".utf8).write(to: file)
    let store = open()
    XCTAssertTrue(store.quit())
    store.editors[UUID()] = { [weak store] in
      store?.editors = [:]
      store?.addTask("Keep")
    }
    XCTAssertFalse(store.quit())
    let url = folder.appending(path: "copy.json")
    try store.exportJSON(to: url)
    let copy = try Portable.decode(Data(contentsOf: url), DateFormat(.current))
    XCTAssertEqual(copy.tasks.map(\.title), ["Keep"])
  }

  func testRecoveryKeepsTheOriginalAndNewEdits() throws {
    let original = Data("damaged".utf8)
    try original.write(to: file)
    let store = open()
    let backups = try XCTUnwrap(store.backupFolder)
    try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
    let backup = backups.appending(path: "earlier.json")
    try original.write(to: backup)
    XCTAssertEqual(store.backups, [backup])
    XCTAssertThrowsError(try store.recover(from: backup))
    XCTAssertEqual(try Data(contentsOf: file), original)
    store.addTask("New")
    let format = DateFormat(.current)
    try Portable.encode(Journal(notes: [Note(text: "Old")]), format).write(to: backup)
    try store.recover(from: backup)
    XCTAssertNil(store.storageError)
    XCTAssertEqual(open().data.notes.map(\.text), ["Old"])
    let edits = try XCTUnwrap(store.backups.first { $0.lastPathComponent.hasPrefix("Edits") })
    XCTAssertEqual(try Portable.decode(Data(contentsOf: edits), format).tasks.map(\.title), ["New"])
    XCTAssertEqual(try savedOriginal(), original)
  }
  private func savedOriginal() throws -> Data {
    let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    return try Data(contentsOf: XCTUnwrap(files.first { $0.lastPathComponent.hasPrefix("KronPal before") }))
  }
  func testRecoveryMovesANewerDatabaseAside() throws {
    let sql = try SQLite(file.path)
    try sql.run("PRAGMA user_version = 99")
    sql.close()
    let original = try Data(contentsOf: file)
    let store = open()
    XCTAssertFalse(store.isSaved)
    let backup = folder.appending(path: "backup.json")
    try Portable.encode(Journal(), DateFormat(.current)).write(to: backup)
    try store.recover(from: backup)
    XCTAssertTrue(store.isSaved)
    XCTAssertEqual(try savedOriginal(), original)
  }

  func testDamagedFilesAreLeftAlone() async throws {
    let garbage = Data("not a journal".utf8)
    try garbage.write(to: legacy)
    let store = open()
    XCTAssertFalse(store.isSaved)
    let problem = try XCTUnwrap(store.storageError)
    await store.connect(.calendar)
    await store.refreshConnection()
    XCTAssertTrue(store.connected(.calendar))
    XCTAssertFalse(store.save())
    XCTAssertEqual(store.storageError, problem)
    XCTAssertNil(store.errorMessage)
    XCTAssertTrue(store.syncErrors.isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    try garbage.write(to: file)
    let again = open()
    again.addTask("Lost")
    XCTAssertFalse(again.isSaved)
    XCTAssertEqual(try Data(contentsOf: file), garbage)
    // The same for one from a newer version.
    try FileManager.default.removeItem(at: file)
    try FileManager.default.removeItem(at: legacy)
    let working = open()
    working.addTask("A")
    let sql = try SQLite(file.path)
    try sql.run("PRAGMA user_version = 99")
    sql.close()
    XCTAssertFalse(open().isSaved)
    // A file that is gone is noticed.
    try FileManager.default.removeItem(at: file)
    XCTAssertFalse(working.save())
    XCTAssertNotNil(working.storageError)
  }
  func testSaveFailureSurvivesSyncUntilSavingWorksAgain() async throws {
    let fake = FakeCalendarService()
    let store = Store(file: file, service: fake)
    let sql = try SQLite(file.path)
    try sql.run(
      """
      CREATE TRIGGER fail_save BEFORE INSERT ON device_setting
      BEGIN SELECT RAISE(ABORT, 'Disk full'); END
      """)
    await store.connect(.calendar)
    let problem = try XCTUnwrap(store.storageError)
    XCTAssertFalse(store.save())
    fake.denied = [.reminders]
    await store.connect(.reminders)
    XCTAssertNotNil(store.syncErrors[.reminders])
    XCTAssertEqual(store.storageError, problem)
    await store.refreshConnection()
    XCTAssertNil(store.syncErrors[.calendar])
    XCTAssertNotNil(store.syncErrors[.reminders], "Loading events says nothing about reminders")
    XCTAssertEqual(store.storageError, problem)
    try sql.run("DROP TRIGGER fail_save")
    XCTAssertTrue(store.save())
    XCTAssertNil(store.storageError)
    XCTAssertTrue(open().connected(.calendar))
  }
  func testFailedReminderIDReplacementReportsStorageError() async throws {
    let fake = FakeCalendarService()
    let store = Store(file: file, service: fake)
    let old = WorkItem(title: "Milk", touched: store.now, reminderID: "local")
    store.data.tasks = [old]
    fake.reminders = [WorkItem(title: "Milk", touched: store.now, reminderID: "shared")]
    fake.localIDs = ["local": "shared"]
    try FileManager.default.removeItem(at: file)
    await store.connect(.reminders)
    XCTAssertNotNil(store.storageError)
    XCTAssertTrue(store.syncErrors.isEmpty)
    XCTAssertEqual(store.data.tasks, [old])
  }

  func testOnlyChangedFieldsAreWritten() throws {
    let store = open()
    let a = store.addTask("A")
    store.addTask("B")
    let database = try XCTUnwrap(store.database)
    try database.markSent(database.outgoing())
    XCTAssertTrue(try database.outgoing().isEmpty)
    let old = try XCTUnwrap(database.outgoing(all: true).first { $0.id == a.id.uuidString })
    store.rename(a, "A2")
    let sent = try database.outgoing()
    XCTAssertEqual(sent.map(\.id), [a.id.uuidString])
    XCTAssertGreaterThan(sent[0].stamp("title"), old.stamp("title"))
    XCTAssertEqual(sent[0].stamp("deadline"), old.stamp("deadline"))
    // A change during the transfer stays on the list.
    store.rename(a, "A3")
    try database.markSent(sent)
    XCTAssertEqual(try database.outgoing().count, 1)
  }

  func testDraftNeverBecomesASavedParent() throws {
    let store = open()
    let project = Project(name: "P", color: .blue)
    store.data.projects = [project]
    let a = store.addTask("A", projectID: project.id)
    let b = store.addTask("B", projectID: project.id)
    store.addTask("C", projectID: project.id)
    let draft = store.beginDraft(in: project.id, at: DropMark(item: .task(a.id), edge: .bottom))
    store.indent(b)
    let rows = try XCTUnwrap(store.database).outgoing()
    XCTAssertFalse(rows.contains { $0.id == draft.uuidString })
    XCTAssertEqual(rows.first { $0.id == b.id.uuidString }?.values["parent_id"], .null)
    store.finishDraft("")
    store.undo()
    store.redo()
    let reopened = open()
    XCTAssertEqual(reopened.data.tasks.map(\.title), ["A", "B", "C"])
    XCTAssertNil(reopened.task(b.id)?.parentID)
  }
  func testMissingParentCanReturnAfterReopening() throws {
    let store = open()
    let project = Project(name: "P", color: .blue)
    store.data.projects = [project]
    let parent = WorkItem(
      title: "Parent", projectID: project.id, groupID: project.groups[0].id, touched: .now)
    let child = store.addTask("Child", projectID: project.id, parentID: parent.id)
    let reopened = open()
    XCTAssertNil(try XCTUnwrap(reopened.task(child.id)).parentID)
    reopened.rename(child, "Renamed")
    reopened.data.tasks.append(parent)
    XCTAssertEqual(open().children(parent.id).map(\.title), ["Renamed"])
  }
  func testOrderSurvivesManyMoves() throws {
    let store = open()
    var random = SystemRandomNumberGenerator()
    for i in 0..<12 { store.addTask("\(i)") }
    for _ in 0..<300 {
      var tasks = store.data.tasks
      // Always into the same gap at first, which uses up the room there.
      let item = tasks.remove(at: Int.random(in: 2..<12, using: &random))
      tasks.insert(item, at: 1)
      store.data.tasks = tasks
    }
    XCTAssertEqual(open().data.tasks.map(\.id), store.data.tasks.map(\.id))
    store.data.tasks.shuffle()
    XCTAssertEqual(open().data.tasks.map(\.id), store.data.tasks.map(\.id))
  }
  func testMovingOneItemWritesOneItem() {
    let ids = (0..<50).map { "\($0)" }
    let positions = Order.fix(ids, [:])
    XCTAssertEqual(positions.count, 50)
    XCTAssertTrue(Order.fix(ids, positions).isEmpty)
    var moved = ids
    moved.insert(moved.remove(at: 40), at: 3)
    XCTAssertEqual(Array(Order.fix(moved, positions).keys), ["40"])
    // Two devices can end up with the same position.
    let tied = ["a": 1.0, "b": 1.0]
    XCTAssertTrue(Order.fix(["a", "b"], tied).isEmpty)
    let fixed = tied.merging(Order.fix(["a", "c", "b"], tied)) { $1 }
    XCTAssertLessThan(fixed["a"]!, fixed["c"]!)
    XCTAssertLessThan(fixed["c"]!, fixed["b"]!)
  }

  func testDates() throws {
    for text in ["2026-12-25T09:30:00.123Z", "2024-02-29T23:59:59.999Z", "1969-12-31T00:00:00.000Z"] {
      XCTAssertEqual(DateFormat.instant(try XCTUnwrap(DateFormat.instant(text))), text)
    }
    let reference = Date(timeIntervalSince1970: 1_797_930_000)
    XCTAssertEqual(
      DateFormat.instant(reference), reference.formatted(.iso8601).dropLast() + ".000Z")
    XCTAssertEqual(DateFormat.instant("2026-12-22T10:00:00+01:00"), DateFormat.instant("2026-12-22T09:00:00.000Z"))
    for bad in ["2026-02-30T00:00:00.000Z", "tomorrow", "2026-12-25"] {
      XCTAssertNil(DateFormat.instant(bad), bad)
    }
    let format = DateFormat(.current)
    for bad in ["2026-02-30", "2026-13-01", "2026-12-25T25:00", "x", ""] {
      XCTAssertNil(format.local(bad), bad)
    }
    let due = try XCTUnwrap(format.local("2026-12-25T15:00:00"))
    XCTAssertEqual(format.deadline(due), "2026-12-25T15:00:00")
  }
  func testDaysStayTheSameWhenTravelling() throws {
    var berlin = Calendar(identifier: .gregorian)
    berlin.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
    var hawaii = berlin
    hawaii.timeZone = try XCTUnwrap(TimeZone(identifier: "Pacific/Honolulu"))
    let christmas = try XCTUnwrap(DateFormat(berlin).local("2026-12-25"))
    let store = open(calendar: berlin)
    let task = store.addTask("Gifts", deadline: christmas)
    store.data.log = [Entry(taskID: task.id, day: christmas, seconds: 60)]
    let there = open(calendar: hawaii)
    XCTAssertEqual(there.data.tasks[0].deadline, DateFormat(hawaii).local("2026-12-25"))
    XCTAssertEqual(there.data.log[0].day, DateFormat(hawaii).local("2026-12-25"))
    // The same without starting again.
    let start = store.now
    store.update(task.id) { $0.start = start }
    store.use(hawaii)
    XCTAssertEqual(store.data.tasks[0].deadline, there.data.tasks[0].deadline)
    XCTAssertEqual(store.data.log[0].day, there.data.log[0].day)
    XCTAssertEqual(store.data.tasks[0].start, DateFormat.instant(DateFormat.instant(start)))
    XCTAssertEqual(store.today, hawaii.startOfDay(for: start))
    XCTAssertEqual(try store.database?.outgoing().contains { $0.table == "time_entry" }, true)
    store.addTask("New", deadline: christmas.addingTimeInterval(11 * 3600))
    XCTAssertEqual(open(calendar: berlin).data.tasks.last?.deadline, christmas)
  }

  func testDeletedProjectCanBeRestored() throws {
    let store = open()
    store.data = full()
    let format = DateFormat(.current)
    let exam = store.data.projects[0]
    // Its running timer ends for good.
    store.data.session = nil
    let before = store.data.rows(format)
    store.deleteProject(exam.id)
    store.addTask("Later")
    store.delete(store.data.tasks.last!)
    let deletions = try XCTUnwrap(store.database).deletions()
    XCTAssertEqual(deletions.map(\.title), ["Later", exam.name])
    try store.restore(deletions[1])
    let after = store.data.rows(format)
    for table in ["project", "task_group", "task", "note", "hidden_reminder"] {
      XCTAssertEqual(after[table], before[table], table)
    }
    XCTAssertEqual(
      Set(after["time_entry"]!.map(\.id)), Set(before["time_entry"]!.map(\.id)))
    XCTAssertEqual(try store.database?.deletions().map(\.title), ["Later"])
  }
  func testOldDeletionsAreErased() throws {
    var date = Date()
    let make = { [file] in
      Store(clock: AppClock { date }, file: file, service: FakeCalendarService())
    }
    let store = make()
    let task = store.addTask("Secret")
    store.delete(task)
    date += 31 * 86400
    XCTAssertEqual(try store.database?.deletions(), [])
    let row = try make().database?.outgoing(all: true).first { $0.id == task.id.uuidString }
    XCTAssertEqual(row?.values["title"], .text(""))
  }

  // MARK: Files

  func testExportContainsEverything() throws {
    let journal = full()
    let format = DateFormat(.current)
    let data = try Portable.encode(journal, format)
    let copy = try Portable.decode(data, format)
    var expected = journal.rows(format)
    expected["timer"] = []
    XCTAssertEqual(copy.rows(format), expected)
    XCTAssertEqual(try Portable.encode(copy, format), data)
  }
  func testImportReplacesAndBacksUp() throws {
    let export = folder.appending(path: "export.json")
    let format = DateFormat(.current)
    let journal = full()
    try Portable.encode(journal, format).write(to: export)
    let store = open()
    store.data.assistant.eventNames = true
    let old = store.addTask("Old")
    store.start(old)
    try store.importFile(export)
    XCTAssertNil(store.task(old.id))
    XCTAssertNil(store.data.session)
    XCTAssertFalse(store.canUndo)
    // Settings of this device stay, such as what AI apps may do.
    XCTAssertFalse(store.data.assistant.enabled)
    XCTAssertTrue(store.data.assistant.eventNames)
    let expected = journal.rows(format)
    XCTAssertEqual(open().data.rows(format)["task"], expected["task"])
    let backup = try XCTUnwrap(store.backups.first { $0.path.contains("before import") })
    try store.importFile(backup)
    XCTAssertEqual(store.data.tasks.map(\.title), ["Old"])
    // Files of older versions work too.
    try JSONEncoder().encode(journal).write(to: export)
    try store.importFile(export)
    XCTAssertEqual(store.data.rows(format)["task"], expected["task"])
  }
  func testImportKeepsReminderListsTurnedOff() async throws {
    let fake = FakeCalendarService()
    let list = SyncSource(id: "L", kind: .reminders, title: "L", account: "iCloud", color: 0)
    fake.sources = [list]
    fake.reminders = [WorkItem(title: "Milk", touched: .now, reminderID: "Milk", listID: "L")]
    let store = Store(file: file, service: fake)
    await store.connect(.reminders)
    let task = try XCTUnwrap(store.data.tasks.first)
    store.update(task.id) { $0.start = store.now }
    store.setSynced(list, false)
    let export = folder.appending(path: "export.json")
    try Portable.encode(store.data, DateFormat(.current)).write(to: export)
    try store.importFile(export)
    let imported = try XCTUnwrap(store.data.tasks.first)
    XCTAssertEqual(imported.reminderID, "Milk")
    XCTAssertFalse(store.isSyncedReminder(imported))
    store.toggleDone(imported)
    XCTAssertTrue(fake.completions.isEmpty)
  }
  func testImportExplainsProblemsAndChangesNothing() throws {
    let store = open()
    store.addTask("Kept")
    let file = folder.appending(path: "bad.json")
    for (text, problem) in [
      ("[]", "not a KronPal file"), (#"{"format":"kronpal","version":3}"#, "newer version"),
      (#"{"format":"kronpal","version":1,"task":[{}]}"#, "title"),
      (#"{"format":"kronpal","version":1,"task":[{"title":"A","done":"yes"}]}"#, "done"),
      (#"{"format":"kronpal","version":1,"task":[{"title":"A","deadline":"soon"}]}"#, "soon"),
      (#"{"format":"kronpal","version":1,"task":[{"title":"A","estimate_minutes":1e18}]}"#, "range"),
      (#"{"format":"kronpal","version":1,"task":[{"title":"A","id":"1"}]}"#, "UUID"),
      (
        #"{"format":"kronpal","version":1,"task_group":[{"name":"A","project_id":"\#(UUID())"}]}"#,
        "project is not in the file"
      ),
      (
        #"{"format":"kronpal","version":1,"time_block":[{"project_id":"\#(UUID())","start":"2026-12-25T09:00:00.000Z","minutes":60}]}"#,
        "project is not in the file"
      ),
      (
        #"{"format":"kronpal","version":1,"habit":[{"task_id":"\#(UUID())","since":"2026-12-01","every":1,"unit":"day"}]}"#,
        "task is not in the file"
      ),
    ] {
      try Data(text.utf8).write(to: file)
      XCTAssertThrowsError(try store.importFile(file)) {
        XCTAssertTrue($0.localizedDescription.contains(problem), $0.localizedDescription)
      }
    }
    XCTAssertEqual(store.data.tasks.map(\.title), ["Kept"])
    // The least that works, as another app would write it.
    try Data(
      #"{"format":"kronpal","version":1,"task":[{"title":"A"},{"title":"B","done":true}]}"#.utf8
    ).write(to: file)
    try store.importFile(file)
    XCTAssertEqual(store.data.tasks.map(\.title), ["A", "B"])
  }
  func testDailyBackupWaitsForMoreThanADraftOrCalendarCache() throws {
    let store = open()
    store.beginDraft(in: nil)
    store.data.events = [Appointment(title: "Apple", start: Date(), duration: 30, externalID: "x")]
    store.backUp()
    XCTAssertTrue(store.backups.isEmpty)
    store.data.events[0].externalID = nil
    store.backUp()
    let url = try XCTUnwrap(store.backups.first)
    let copy = try Portable.decode(Data(contentsOf: url), DateFormat(.current))
    XCTAssertTrue(copy.tasks.isEmpty)
    XCTAssertEqual(copy.events.map(\.title), ["Apple"])
  }
  func testDailyBackupKeepsTimeAfterItsTaskIsGone() throws {
    let store = open()
    store.data.log = [Entry(taskID: UUID(), day: store.today, seconds: 123)]
    store.backUp()
    let url = try XCTUnwrap(store.backups.first)
    let copy = try Portable.decode(Data(contentsOf: url), DateFormat(.current))
    XCTAssertEqual(copy.log, store.data.log)
  }
  func testBackupsOncePerDay() throws {
    var date = Date()
    let store = Store(clock: AppClock { date }, file: file, service: FakeCalendarService())
    let blocked = folder.appending(path: "Backups")
    try Data().write(to: blocked)
    store.addTask("A")
    store.tick()
    XCTAssertNotNil(store.backupError)
    try FileManager.default.removeItem(at: blocked)
    date += 601
    store.tick()
    XCTAssertNil(store.backupError)
    XCTAssertEqual(store.backups.count, 1)
    let own = ["2020-01-01 copy.json", "my before import.json"]
    for name in own { try Data().write(to: blocked.appending(path: name)) }
    let named = blocked.appending(path: "2020-01-02.json")
    try FileManager.default.createDirectory(at: named, withIntermediateDirectories: true)
    for _ in 0..<33 {
      date += 86400
      store.tick()
      store.tick()
    }
    XCTAssertNil(store.backupError)
    let names = Set(store.backups.map(\.lastPathComponent))
    XCTAssertEqual(names.count, 32)
    XCTAssertTrue(names.isSuperset(of: own), "Files KronPal did not make stay")
    XCTAssertTrue(FileManager.default.fileExists(atPath: named.path))
    XCTAssertTrue(names.contains(DateFormat(.current).day(date) + ".json"))
  }
  func testOpenFolderFiles() throws {
    var journal = full()
    journal.projects[1].name = "Home/Garden: 1"
    journal.projects[2].name = "home-garden- 1"
    journal.tasks[0].title = "Comma, \"quote\"\nand line"
    journal.tasks[0].start = Date(timeIntervalSince1970: 1_797_930_000)
    journal.notes.append(Note(text: "Two\nlines"))
    let files = try OpenFiles(journal: journal, calendar: .current).all()
    XCTAssertEqual(
      Set(files.keys),
      [
        "kronpal.json", "README.md", "inbox.md", "time.csv", "plan.ics",
        "projects/Statistics exam.md", "projects/Home-Garden- 1.md", "projects/home-garden- 1 2.md",
      ])
    func text(_ name: String) -> String { String(decoding: files[name] ?? Data(), as: UTF8.self) }
    let exam = text("projects/Statistics exam.md")
    XCTAssertTrue(exam.contains("## Practice problems"))
    XCTAssertTrue(exam.contains("\n  - [x] Read sections 4.1–4.3 (36 min)"))
    XCTAssertTrue(exam.contains("- [x] Comma, \"quote\" and line"))
    XCTAssertTrue(text("inbox.md").contains("- Two\n  lines"))
    XCTAssertTrue(text("time.csv").contains("\"Comma, \"\"quote\"\"\nand line\""))
    XCTAssertTrue(text("plan.ics").contains("DTSTART:20261222T090000Z"))
    XCTAssertTrue(text("plan.ics").contains("SUMMARY:✓ Comma\\, \"quote\" and line"))

    let target = folder.appending(path: "KronPal")
    try OpenFolder.write(files, to: target)
    let own = target.appending(path: "projects/My own.md")
    try Data("# Mine".utf8).write(to: own)
    journal.projects.removeFirst()
    try OpenFolder.write(OpenFiles(journal: journal, calendar: .current).all(), to: target)
    let left = try FileManager.default.contentsOfDirectory(
      atPath: target.appending(path: "projects").path)
    XCTAssertEqual(Set(left), ["My own.md", "Home-Garden- 1.md", "home-garden- 1 2.md"])
  }
  func testChoosingAFolderProtectsFilesBesideACopiedExport() throws {
    let store = open()
    let files = try OpenFiles(journal: full(), calendar: .current).all()
    let mine = Data("My own file".utf8)
    let target = folder.appending(path: "KronPal")
    try OpenFolder.write(files, to: target)
    for name in ["README.md", "time.csv", "inbox.md", "plan.ics"] {
      let url = target.appending(path: name)
      try mine.write(to: url)
      XCTAssertEqual(OpenFolder.freeName(in: folder), "KronPal 2")
      try XCTUnwrap(files[name]).write(to: url)
    }
    XCTAssertEqual(OpenFolder.freeName(in: folder), "KronPal")
    let readme = target.appending(path: "README.md")
    let guide = try XCTUnwrap(files["README.md"])
    try (guide + Data("Changed in a later version".utf8)).write(to: readme)
    XCTAssertEqual(OpenFolder.freeName(in: folder), "KronPal", "Other versions have another guide")
    try mine.write(to: readme)
    store.openFolder.start(store)
    store.openFolder.choose(folder)
    store.openFolder.finish()
    XCTAssertEqual(store.openFolder.target?.lastPathComponent, "KronPal 2")
    XCTAssertEqual(try Data(contentsOf: readme), mine)
    XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appending(path: "KronPal 2/kronpal.json").path))
    store.openFolder.stop()
  }
  func testChosenFolderIsUpdatedAfterRelaunch() throws {
    var store = open()
    store.addTask("First")
    store.openFolder.start(store)
    store.openFolder.choose(folder)
    store.openFolder.finish()
    let target = try XCTUnwrap(store.openFolder.target)
    // As if another version of KronPal had written it.
    let time = target.appending(path: "time.csv")
    try Data("old\n".utf8).write(to: time)
    store = open()
    store.openFolder.start(store)
    store.addTask("Second")
    store.openFolder.finish()
    XCTAssertNotEqual(try Data(contentsOf: time), Data("old\n".utf8))
    let inbox = try String(contentsOf: target.appending(path: "inbox.md"), encoding: .utf8)
    XCTAssertTrue(inbox.contains("Second"))
    store.openFolder.stop()
  }
  func testOpenFolderLeavesOtherFilesAlone() throws {
    let other = folder.appending(path: "KronPal/projects")
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    let mine = Data("# Mine".utf8)
    try mine.write(to: other.appending(path: "Home.md"))
    XCTAssertEqual(OpenFolder.freeName(in: folder), "KronPal 2")
    let files = try OpenFiles(journal: full(), calendar: .current).all()
    let target = folder.appending(path: "KronPal 2")
    try OpenFolder.write(files, to: target)
    XCTAssertEqual(OpenFolder.freeName(in: folder), "KronPal 2", "Our own folder is used again")
    // A file the user put where an outline would go.
    let home = target.appending(path: "projects/Home.md")
    let second = target.appending(path: "projects/Home (KronPal).md")
    try mine.write(to: home)
    try mine.write(to: second)
    for _ in 0..<2 {
      try OpenFolder.write(files, to: target)
      XCTAssertEqual(try Data(contentsOf: home), mine)
      XCTAssertEqual(try Data(contentsOf: second), mine)
      XCTAssertEqual(
        try Data(contentsOf: target.appending(path: "projects/Home (KronPal 2).md")),
        files["projects/Home.md"])
    }
  }
  func testChosenFolderIsFilledAndRemembered() async throws {
    let store = open()
    store.data = full()
    store.openFolder.start(store)
    store.openFolder.choose(folder)
    store.openFolder.finish()
    let json = folder.appending(path: "KronPal/kronpal.json")
    let first = try Data(contentsOf: json)
    let again = OpenFolder()
    again.start(store)
    XCTAssertEqual(again.target?.lastPathComponent, "KronPal")
    store.addTask("New")
    again.finish()
    XCTAssertNotEqual(try Data(contentsOf: json), first)
    again.stop()
    XCTAssertTrue(FileManager.default.fileExists(atPath: json.path))
  }
  func testRestoredTasksDropLostReminders() throws {
    let store = open()
    store.data.sync.enabled = [.reminders]
    store.data.sync.reminderIDs = ["local": "milk"]
    store.data.tasks = ["milk", "gone"].map {
      WorkItem(title: $0, start: Date(), touched: Date(), reminderID: $0)
    }
    let export = folder.appending(path: "export.json")
    try Portable.encode(store.data, DateFormat(.current)).write(to: export)
    try store.importFile(export)
    XCTAssertEqual(store.data.tasks.map(\.reminderID), ["milk", nil])
  }
  func testFormatIsDocumented() throws {
    let url = try XCTUnwrap(Bundle.main.url(forResource: "Format", withExtension: "md"))
    let text = try String(contentsOf: url, encoding: .utf8)
    for table in Schema.tables {
      XCTAssertTrue(text.contains(table.name), table.name)
      for column in table.columns {
        XCTAssertTrue(text.contains("`\(column.name)`"), "\(table.name).\(column.name)")
      }
    }
  }
}
