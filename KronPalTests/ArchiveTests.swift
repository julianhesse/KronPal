import XCTest

@testable import KronPal

@MainActor final class ArchiveTests: XCTestCase {
  private var folder = URL.temporaryDirectory
  override func setUp() async throws {
    folder = .temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }
  override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }
  private var file: URL { folder.appending(path: "kronpal.sqlite") }
  private func open() -> Store { Store(file: file, service: FakeCalendarService()) }

  /// A project with the groups One and Two.
  private func fill(_ store: Store) -> Project {
    let project = Project(
      name: "P", color: .blue, groups: [TaskGroup(name: "One"), TaskGroup(name: "Two")])
    store.data.projects = [project]
    return project
  }
  private func titles(_ store: Store) -> Set<String> {
    Set(
      store.agenda.map(\.label) + store.attention.map(\.title) + store.anytime.map(\.title)
        + store.focusLists(in: store.currentPlace).flatMap(\.tasks).map(\.title))
  }

  func testArchivedProjectIsOutOfTheWayUntilItIsRestored() {
    let store = Store(service: FakeCalendarService())
    let project = fill(store)
    let tomorrow = store.day(1).addingTimeInterval(36000)
    store.addTask("Planned", projectID: project.id, start: tomorrow)
    store.addTask("Late", projectID: project.id, deadline: store.day(-1))
    store.addTask("Loose", projectID: project.id)
    let done = store.addTask("Done", projectID: project.id, start: tomorrow)
    store.update(done.id) { $0.setDone(true) }
    store.reserve(project.id, start: tomorrow)
    let tasks = store.data.tasks
    let shown = titles(store)
    XCTAssertEqual(shown, ["Planned", "Late", "Loose", "Done", "P"])
    store.archive(project.id)
    XCTAssertTrue(store.activeProjects.isEmpty)
    XCTAssertEqual(store.archivedProjects.map(\.id), [project.id])
    // What was done stays on the calendar.
    XCTAssertEqual(titles(store), ["Done"])
    XCTAssertTrue(store.upcoming.isEmpty)
    XCTAssertNil(store.next)
    XCTAssertEqual(store.data.tasks, tasks)
    store.unarchive(project.id)
    XCTAssertEqual(titles(store), shown)
  }
  func testSearchAndTagsLeaveOutTheArchive() {
    let store = Store(service: FakeCalendarService())
    let project = fill(store)
    let (one, two) = (project.groups[0].id, project.groups[1].id)
    let a = store.addTask("Call A", projectID: project.id, groupID: one)
    let b = store.addTask("Call B", projectID: project.id, groupID: two)
    store.update(a.id) { $0.tags = ["old", "phone"] }
    store.update(b.id) { $0.tags = ["phone"] }
    XCTAssertEqual(store.tags.map(\.name), ["old", "phone"])
    store.archive(one)
    for order in [TaskOrder.match, .newest, .project] {
      XCTAssertEqual(store.found(TaskSearch(text: "call"), by: order).map(\.id), [b.id])
    }
    XCTAssertEqual(store.tags, [TagCount(name: "phone", open: 1)])
    XCTAssertNil(store.duplicate(a))
    store.unarchive(one)
    XCTAssertEqual(store.found(TaskSearch(text: "call")).count, 2)
    XCTAssertEqual(store.tags.map(\.name), ["old", "phone"])
  }
  func testDraftWhoseGroupWasArchivedMeanwhileGoesToAnother() {
    let store = Store(service: FakeCalendarService())
    let project = fill(store)
    let id = store.beginDraft(in: project.id)
    XCTAssertEqual(store.task(id)?.groupID, project.groups[0].id)
    store.data.setArchived(project.groups[0].id, .now)
    XCTAssertTrue(store.finishDraft("New"))
    XCTAssertEqual(store.task(id)?.groupID, project.groups[1].id)
    store.finishDraft("")
    let next = store.beginDraft(in: project.id)
    XCTAssertEqual(store.task(next)?.groupID, project.groups[1].id)
  }
  func testArchivedGroupLeavesTheRestOfTheProject() throws {
    let store = Store(service: FakeCalendarService())
    let project = fill(store)
    let (one, two) = (project.groups[0].id, project.groups[1].id)
    store.addTask("A", projectID: project.id, groupID: one)
    let b = store.addTask("B", projectID: project.id, groupID: two)
    store.archive(one)
    XCTAssertEqual(titles(store), ["B"])
    XCTAssertEqual(store.activeProjects[0].groups.map(\.id), [two])
    XCTAssertEqual(store.progress(project).total, 1)
    // New tasks go where they can be seen.
    XCTAssertEqual(store.addTask("C", projectID: project.id).groupID, two)
    // The last group stays.
    store.archive(two)
    XCTAssertNil(try XCTUnwrap(store.project(project.id)).groups[1].archived)
    // Renaming and removing groups leaves the archived one alone.
    let shown = store.activeProjects[0]
    var rename = ProjectDraft(.group(shown.groups[0]), store: store)
    rename.title = "Second"
    rename.apply(to: shown, store: store)
    XCTAssertEqual(store.project(project.id)?.groups.map(\.name), ["One", "Second"])
    ProjectDraft(.remove(shown.groups[0]), store: store).apply(to: shown, store: store)
    let changed = try XCTUnwrap(store.project(project.id))
    XCTAssertEqual(changed.groups.map(\.name), ["One", "Tasks"])
    XCTAssertEqual(store.task(b.id)?.groupID, changed.groups[1].id)
  }
  func testArchivingEndsTheTimerAndCanBeUndone() {
    var date = Date(timeIntervalSince1970: 1_797_930_000.1234)
    let store = Store(clock: AppClock { date }, service: FakeCalendarService())
    let project = fill(store)
    let task = store.addTask("A", projectID: project.id)
    store.start(task)
    date += 300
    store.archive(project.id)
    XCTAssertNil(store.current)
    XCTAssertEqual(store.invested(task.id), 300, accuracy: 0.01)
    XCTAssertEqual(store.undoTitle, "Undo Archive")
    store.undo()
    XCTAssertNil(store.project(project.id)?.archived)
    store.start(task)
    store.redo()
    XCTAssertNotNil(store.project(project.id)?.archived)
    XCTAssertNil(store.current)
    store.unarchive(project.id)
    store.undo()
    XCTAssertNotNil(store.project(project.id)?.archived)
  }
  func testArchiveIsSavedAndExported() throws {
    let store = open()
    let project = fill(store)
    store.archive(project.groups[0].id)
    store.archive(project.id)
    let again = open()
    XCTAssertEqual(again.data.projects, store.data.projects)
    // Undo still recognizes the date after everything was loaded again.
    store.data = again.data
    store.undo()
    XCTAssertNil(store.data.projects[0].archived)
    store.redo()
    let format = DateFormat(.current)
    let copy = try Portable.decode(Portable.encode(store.data, format), format)
    XCTAssertEqual(copy.projects, store.data.projects)
    let files = try OpenFiles(journal: store.data, calendar: .current).all()
    let text = String(decoding: try XCTUnwrap(files["projects/P.md"]), as: UTF8.self)
    XCTAssertTrue(text.contains("\narchived: "))
    XCTAssertTrue(text.contains("## One (archived)"))
  }
  func testDatabaseFromBeforeTheArchiveGetsItsFields() throws {
    let project = fill(open())
    let sql = try SQLite(file.path)
    for table in ["project", "task_group"] {
      try sql.run("ALTER TABLE \(table) DROP COLUMN archived_at")
    }
    sql.close()
    let store = open()
    XCTAssertNil(store.storageError)
    XCTAssertEqual(store.data.projects.map(\.id), [project.id])
    store.archive(project.id)
    XCTAssertNil(store.storageError)
    XCTAssertNotNil(open().data.projects.first?.archived)
  }
  func testDevicesArchivingDifferentGroupsKeepOne() throws {
    let store = open()
    var project = fill(store)
    project.groups[0].archived = Date(timeIntervalSince1970: 1_000)
    project.groups[1].archived = Date(timeIntervalSince1970: 2_000)
    store.data.projects = [project]
    let again = open()
    XCTAssertEqual(again.data.projects[0].groups.map { $0.archived == nil }, [true, false])
    // It is saved with the next change, so it does not go away again.
    again.addTask("A", projectID: project.id)
    again.data.projects[0].groups.append(TaskGroup(name: "Three"))
    XCTAssertEqual(open().activeProjects[0].groups.map(\.name), ["One", "Three"])
  }
  func testAssistantLeavesTheArchiveAlone() throws {
    let store = Store(service: FakeCalendarService())
    store.data.assistant.enabled = true
    let project = fill(store)
    let task = store.addTask("A", projectID: project.id)
    let tools = AssistantTools(store: store)
    store.archive(project.groups[0].id)
    func count(_ tool: String, _ key: String) throws -> Int? {
      (try tools.call(tool, [:])[key] as? [Any])?.count
    }
    XCTAssertEqual(try count("list_projects", "projects"), 1)
    XCTAssertEqual(try count("list_tasks", "tasks"), 0)
    let id = task.id.uuidString
    for new in [
      ["title": "B", "group_id": project.groups[0].id.uuidString], ["title": "B", "parent_id": id],
    ] { XCTAssertThrowsError(try tools.call("create_tasks", ["tasks": [new]])) }
    XCTAssertThrowsError(
      try tools.call(
        "schedule_tasks", ["changes": [["task_id": id, "start": "2030-01-01T10:00"]]]))
    store.archive(project.id)
    XCTAssertEqual(try count("list_projects", "projects"), 0)
    XCTAssertThrowsError(try tools.call("list_tasks", ["project_id": project.id.uuidString]))
  }
}
