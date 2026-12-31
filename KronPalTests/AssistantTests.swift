import XCTest

@testable import KronPal

@MainActor final class AssistantTests: XCTestCase {
  typealias JSON = [String: Any]
  private func make() -> (Store, AssistantTools) {
    let store = Store.demo()
    store.data.assistant.enabled = true
    return (store, AssistantTools(store: store))
  }
  private func rows(_ json: JSON, _ key: String) -> [JSON] { json[key] as? [JSON] ?? [] }

  func testOffByDefault() throws {
    let store = Store.demo()
    XCTAssertThrowsError(try AssistantTools(store: store).call("list_projects", [:]))
  }
  func testReadsProjectsAndTasks() throws {
    let (store, tools) = make()
    let projects = rows(try tools.call("list_projects", [:]), "projects")
    XCTAssertEqual(projects.map { $0["name"] as? String }, store.data.projects.map(\.name))
    XCTAssertEqual(projects[0]["tasks_done"] as? Int, 4)
    let exam = projects[0]["id"]!
    let open = rows(try tools.call("list_tasks", ["project_id": exam]), "tasks")
    XCTAssertFalse(open.isEmpty)
    XCTAssertTrue(open.allSatisfy { $0["done"] as? Bool == false })
    let flagged = try tools.call("list_tasks", ["needs_attention_only": true, "limit": 1])
    XCTAssertEqual(flagged["total"] as? Int, 2)
    XCTAssertEqual(rows(flagged, "tasks").count, 1)
    let task = store.addTask("Clean")
    store.setRhythm(task.id, .after(4, .day))
    store.toggleDone(task)
    let habit = rows(try tools.call("list_tasks", ["search": "Clean"]), "tasks").last
    XCTAssertEqual(habit?["repeats"] as? String, "Every 4 days")
    XCTAssertEqual(habit?["health_percent"] as? Int, 100)
    XCTAssertEqual(habit?["done"] as? Bool, false)
    XCTAssertEqual(habit?["next_due"] as? String, Day(store.day(4), in: store.calendar).text)
  }
  func testEventNamesArePrivateUnlessShared() throws {
    let (store, tools) = make()
    func titles() throws -> [String] {
      rows(rows(try tools.call("get_agenda", ["days": 1]), "days")[0], "items")
        .filter { $0["type"] as? String == "event" }.compactMap { $0["title"] as? String }
    }
    XCTAssertEqual(Set(try titles()), ["Busy"])
    store.data.assistant.eventNames = true
    XCTAssertTrue(try titles().contains("Dentist appointment"))
  }
  func testFreeTimeSkipsThePastAndEverythingPlanned() {
    let (store, tools) = make()
    let free = tools.free(on: store.today)
    XCTAssertFalse(free.isEmpty)
    for slot in free {
      XCTAssertGreaterThanOrEqual(slot.start, store.now)
      for item in store.agenda(on: store.today) {
        XCTAssertFalse(item.start < slot.end && item.end > slot.start)
      }
    }
    XCTAssertTrue(tools.free(on: store.day(-1)).isEmpty)
    let empty = tools.free(on: store.day(300))
    XCTAssertEqual(empty.map { $0.duration / 60 }, [600])
  }
  func testCreatesTasksWithSubtasksAsOneUndoStep() throws {
    let (store, tools) = make()
    let project = store.data.projects[0]
    let before = store.data.tasks
    let result = try tools.call(
      "create_tasks",
      [
        "tasks": [
          [
            "title": "Chapter 6", "group_id": project.groups[1].id.uuidString,
            "estimate_minutes": 45, "start": "2027-01-04T10:00", "deadline": "2027-01-05",
            "subtasks": [["title": "Read"], ["title": "Summarize"]],
          ] as JSON, ["title": "Buy pens"],
        ]
      ])
    XCTAssertNil(result["notes"])
    XCTAssertEqual(rows(result, "created").count, 4)
    let new = store.data.tasks.suffix(4).map { $0 }
    XCTAssertEqual(new.map(\.title), ["Chapter 6", "Read", "Summarize", "Buy pens"])
    XCTAssertEqual(new[0].projectID, project.id)
    XCTAssertEqual(new[2].parentID, new[0].id)
    XCTAssertEqual(new[2].groupID, project.groups[1].id)
    XCTAssertEqual(store.calendar.component(.hour, from: new[0].start!), 10)
    XCTAssertNil(new[3].projectID)
    XCTAssertEqual(store.undoTitle, "Undo AI: Add 4 Tasks")
    store.undo()
    XCTAssertEqual(store.redoTitle, "Redo AI: Add 4 Tasks")
    XCTAssertEqual(store.data.tasks, before)
  }
  func testTitlesAreOneShortLine() throws {
    let (store, tools) = make()
    let long = String(repeating: "a", count: 300)
    _ = try tools.call(
      "create_tasks",
      ["tasks": [["title": "\nCall Emily\nabout the exam \n", "subtasks": [["title": long]]]]])
    XCTAssertEqual(store.data.tasks.suffix(2).map(\.title), ["Call Emily about the exam", long])
    let before = store.data.tasks
    for task: JSON in [["title": long + "a"], ["title": "A", "subtasks": [["title": long + "a"]]]] {
      XCTAssertThrowsError(try tools.call("create_tasks", ["tasks": [task]])) {
        XCTAssertTrue($0.localizedDescription.contains("notes"))
      }
    }
    XCTAssertEqual(store.data.tasks, before)
  }
  func testInvalidRequestChangesNothing() {
    let (store, tools) = make()
    let before = store.data.tasks
    let bad: [JSON] = [
      ["title": " "], ["title": "A", "start": "tomorrow"], ["title": "A", "deadline": "2026-02-30"],
      ["title": "A", "project_id": UUID().uuidString], ["title": "A", "estimate_minutes": 0],
      ["title": "A", "estimate_minutes": "long"], ["title": "A", "subtasks": [["title": ""]]],
      ["title": "A", "estimate_minutes": true], ["title": "A", "due": "2026-12-24"],
      ["title": "A", "subtasks": [["title": "B", "subtasks": [["title": "C"]]]]],
    ]
    for task in bad {
      XCTAssertThrowsError(
        try tools.call("create_tasks", ["tasks": [["title": "Fine"], task]]), "\(task)")
    }
    XCTAssertThrowsError(
      try tools.call("schedule_tasks", ["changes": [["task_id": before[0].id.uuidString]]]))
    XCTAssertEqual(store.data.tasks, before)
    XCTAssertFalse(store.canUndo)
    for tool in AssistantCatalog.tools {
      do { _ = try tools.call(tool["name"] as! String, [:]) } catch {
        XCTAssertFalse(error.localizedDescription.contains("Unknown tool"))
      }
    }
  }

  func testTaskStillBeingTypedIsHidden() throws {
    let (store, tools) = make()
    let project = store.data.projects[0]
    func count() throws -> Int? {
      rows(try tools.call("list_projects", [:]), "projects")[0]["tasks"] as? Int
    }
    let tasks = try count()
    let draft = store.beginDraft(
      in: project.id, at: DropMark(item: .group(project.groups[0].id), edge: nil))
    let free = store.freeSlot(60)
    let date = AssistantDates(calendar: store.calendar)
    func agenda() throws -> JSON {
      rows(try tools.call("get_agenda", ["from": date.day(free), "days": 1]), "days")[0]
    }
    let before = try agenda()
    store.change(draft) {
      store.update(draft) { ($0.start, $0.duration) = (free, 60) }
    }
    XCTAssertEqual(try count(), tasks)
    let day = try agenda()
    XCTAssertEqual(day["planned_minutes"] as? Int, before["planned_minutes"] as? Int)
    XCTAssertEqual(rows(day, "free") as NSArray, rows(before, "free") as NSArray)
    XCTAssertFalse(rows(day, "items").contains { $0["task_id"] as? String == draft.uuidString })
    XCTAssertThrowsError(
      try tools.call("create_tasks", ["tasks": [["title": "A", "parent_id": draft.uuidString]]]))
    XCTAssertThrowsError(
      try tools.call(
        "schedule_tasks", ["changes": [["task_id": draft.uuidString, "start": NSNull()]]]))
    let made = try tools.call(
      "create_tasks", ["tasks": [["title": "Over it", "start": date.time(free)]]])
    XCTAssertFalse("\(made["notes"] ?? "")".contains("overlaps"))
  }
  func testSchedulesMovesAndUnschedules() throws {
    let (store, tools) = make()
    let task = store.addTask("Report", estimate: 60)
    func change(_ values: JSON) throws -> JSON {
      try tools.call(
        "schedule_tasks",
        ["changes": [values.merging(["task_id": task.id.uuidString]) { first, _ in first }]])
    }
    _ = try change(["start": "2027-01-04T10:00", "minutes": 90])
    XCTAssertEqual(store.task(task.id)?.minutes, 90)
    _ = try change(["start": "2027-01-05T11:30"])
    XCTAssertEqual(store.task(task.id)?.minutes, 90)
    _ = try change(["start": NSNull()])
    XCTAssertNil(store.task(task.id)?.start)
    XCTAssertEqual(store.task(task.id)?.minutes, 60)
    XCTAssertEqual(store.undoTitle, "Undo AI: Schedule Task")
    store.undo()
    XCTAssertNotNil(store.task(task.id)?.start)
  }
  func testFullDayAndOverlapOnlyAddNotes() throws {
    let (store, tools) = make()
    let result = try tools.call(
      "create_tasks",
      ["tasks": [["title": "Long", "estimate_minutes": 300, "start": "2026-12-22T14:00"]]])
    let notes = (result["notes"] as? [String] ?? []).joined(separator: "\n")
    XCTAssertTrue(notes.contains("overlaps \"Busy\""), notes)
    XCTAssertTrue(notes.contains("above the recommended 480"), notes)
    XCTAssertEqual(store.data.tasks.last?.title, "Long")
  }

  func testLargeRequestsStaySmall() throws {
    let (store, tools) = make()
    let task: JSON = ["title": "A", "start": "2027-01-04T10:00"]
    let before = store.data.tasks
    XCTAssertThrowsError(
      try tools.call(
        "create_tasks",
        ["tasks": Array(repeating: ["title": "A", "subtasks": [task, task]] as JSON, count: 100)]))
    XCTAssertEqual(store.data.tasks, before)
    let result = try tools.call("create_tasks", ["tasks": Array(repeating: task, count: 100)])
    // All at the same time, so the day is not full.
    XCTAssertEqual((result["notes"] as? [String])?.count, 11)
  }
  func testRequestIsSavedOnceAndFailureIsReported() throws {
    let folder = try temporaryFolder()
    let file = folder.appending(path: "journal.json")
    let store = Store(file: file, service: FakeCalendarService())
    store.data.assistant.enabled = true
    let tools = AssistantTools(store: store)
    let request: JSON = ["tasks": [["title": "A"], ["title": "B"]]]
    XCTAssertNil(try tools.call("create_tasks", request)["notes"])
    XCTAssertEqual(
      Store(file: file, service: FakeCalendarService()).data.tasks.count, 2)
    // A file where the folder should be makes saving fail.
    try FileManager.default.removeItem(at: folder)
    try Data().write(to: folder)
    let notes = try tools.call("create_tasks", request)["notes"] as? [String]
    XCTAssertTrue(notes?.first?.contains("could not save") == true)
  }
  func testUndoKeepsWhatAppleRemindersChangedSince() async throws {
    let fake = FakeCalendarService()
    let store = Store(service: fake)
    fake.reminders = [WorkItem(title: "Milk", touched: store.now, reminderID: "milk")]
    await store.connect(.reminders)
    store.data.assistant.enabled = true
    let id = store.data.tasks[0].id
    _ = try AssistantTools(store: store).call(
      "schedule_tasks", ["changes": [["task_id": id.uuidString, "start": "2027-01-04T10:00"]]])
    fake.reminders[0].setDone(true)
    fake.reminders[0].title = "Oat milk"
    await store.refreshConnection()
    store.undo()
    XCTAssertNil(store.task(id)?.start)
    XCTAssertEqual(store.task(id)?.done, true)
    XCTAssertEqual(store.task(id)?.title, "Oat milk")
    XCTAssertTrue(fake.completions.isEmpty)
  }
  func testOpenPopoverKeepsScheduling() throws {
    let (store, tools) = make()
    let task = store.addTask("Report")
    let untouched = TaskDraft(task, store: store)
    var renamed = untouched
    renamed.title = "Final report"
    _ = try tools.call(
      "schedule_tasks",
      ["changes": [["task_id": task.id.uuidString, "start": "2027-01-04T10:00", "minutes": 90]]])
    let scheduled = store.task(task.id)
    untouched.save(in: store)
    XCTAssertEqual(store.task(task.id), scheduled)
    renamed.save(in: store)
    XCTAssertEqual(store.task(task.id)?.title, "Final report")
    XCTAssertEqual(store.task(task.id)?.start, scheduled?.start)
    XCTAssertEqual(store.task(task.id)?.minutes, 90)
  }
  func testNoFreeTimeBeyondLoadedEvents() async throws {
    let store = Store(service: FakeCalendarService())
    await store.connect(.calendar)
    store.data.assistant.enabled = true
    let from = AssistantDates(calendar: store.calendar).day(store.day(365))
    let result = try AssistantTools(store: store).call("get_agenda", ["from": from, "days": 2])
    XCTAssertEqual(rows(result, "days").map { $0["free"] != nil }, [true, false])
    XCTAssertNotNil(result["notes"])
  }
  func testSaysWhenEventsAreUnknown() async throws {
    let fake = FakeCalendarService()
    let store = Store(service: fake)
    store.data.assistant.enabled = true
    let far = AssistantDates(calendar: store.calendar).day(store.day(365))
    func agenda(_ arguments: JSON = [:]) throws -> (days: [JSON], notes: [String]) {
      let result = try AssistantTools(store: store).call("get_agenda", arguments)
      return (rows(result, "days"), result["notes"] as? [String] ?? [])
    }
    let without = try agenda()
    XCTAssertTrue(without.days.allSatisfy { $0["free"] != nil })
    XCTAssertEqual(without.notes.count, 1)
    XCTAssertTrue(without.notes[0].contains("not connected"))

    await store.connect(.calendar)
    XCTAssertTrue(try agenda().notes.isEmpty)

    fake.denied = [.calendar]
    let denied = try agenda(["from": far, "days": 2])
    XCTAssertEqual(denied.days.map { $0["free"] != nil }, [true, false])
    XCTAssertEqual(denied.notes.count, 2)
    XCTAssertTrue(denied.notes[0].contains("no longer allowed"))
    XCTAssertTrue(denied.notes[1].contains("too far ahead"))
  }

  // MARK: Protocol

  private func ask(_ request: JSON) throws -> JSON {
    let line = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
    var server = MCP { _, _ in .init(text: "{}") }
    let answer = try XCTUnwrap(server.respond(to: line))
    XCTAssertFalse(answer.contains("\n"))
    return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(answer.utf8)) as? JSON)
  }
  func testOnlyValidRequestsReachTheApp() {
    var calls = 0
    var server = MCP { _, _ in
      calls += 1
      return .init(text: "{}")
    }
    let call = #""method":"tools/call","params":{"name":"list_projects"}}"#
    for bad in [
      "not json", #"{"id":1,"# + call, #"{"jsonrpc":"2.0","id":null,"# + call,
      #"{"jsonrpc":"2.0","id":1,"# + call,
    ] { XCTAssertTrue(server.respond(to: bad)?.contains("\"error\"") == true, bad) }
    XCTAssertEqual(calls, 0)
    _ = server.respond(
      to: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#)
    XCTAssertNil(server.respond(to: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))
    _ = server.respond(to: #"{"jsonrpc":"2.0","id":1,"# + call)
    XCTAssertEqual(calls, 1)
  }
  func testCurrentProtocol() throws {
    func send(_ method: String, version: String = MCP.version, _ params: JSON = [:]) throws -> JSON
    {
      var params = params
      params["_meta"] = [
        "io.modelcontextprotocol/protocolVersion": version,
        "io.modelcontextprotocol/clientCapabilities": JSON(),
      ]
      return try ask(["jsonrpc": "2.0", "id": "a", "method": method, "params": params])
    }
    let discovered = try XCTUnwrap(send("server/discover")["result"] as? JSON)
    XCTAssertEqual((discovered["supportedVersions"] as? [String])?.first, MCP.version)
    let listed = try XCTUnwrap(send("tools/list")["result"] as? JSON)
    XCTAssertEqual(listed["resultType"] as? String, "complete")
    XCTAssertEqual(rows(listed, "tools").count, 5)
    func hinted(_ hint: String) -> [String] {
      rows(listed, "tools").filter { ($0["annotations"] as? JSON)?[hint] as? Bool == true }
        .compactMap { $0["name"] as? String }
    }
    XCTAssertEqual(hinted("readOnlyHint"), ["list_projects", "list_tasks", "get_agenda"])
    XCTAssertEqual(hinted("destructiveHint"), ["schedule_tasks"])
    let called = try XCTUnwrap(send("tools/call", ["name": "list_projects"])["result"] as? JSON)
    XCTAssertEqual(called["isError"] as? Bool, false)
    func code(_ answer: JSON) -> Int? { (answer["error"] as? JSON)?["code"] as? Int }
    XCTAssertEqual(code(try send("tools/list", version: "1900-01-01")), -32022)
    XCTAssertEqual(code(try send("tools/call", ["name": "delete_everything"])), -32602)
    XCTAssertEqual(code(try send("resources/list")), -32601)
    XCTAssertEqual(
      code(try send("tools/call", ["name": "list_projects", "arguments": ["a"]])), -32602)
    // Clients that begin with a handshake.
    for (requested, version) in [("2025-06-18", "2025-06-18"), ("1999-01-01", "2025-11-25")] {
      let answer = try ask([
        "jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": requested],
      ])
      XCTAssertEqual((answer["result"] as? JSON)?["protocolVersion"] as? String, version)
    }
  }
  func testConnectionNeedsAPathThatStays() {
    XCTAssertTrue(
      AssistantPreferences.isTemporary(
        "/private/var/folders/ab/cd/X/AppTranslocation/0A1B/d/KronPal.app/Contents/MacOS/KronPal"))
    XCTAssertFalse(
      AssistantPreferences.isTemporary("/Applications/KronPal.app/Contents/MacOS/KronPal"))
  }
  func testLinkCarriesRequestsToTheApp() async throws {
    let (_, tools) = make()
    let path = URL.libraryDirectory.appending(path: "t\(UUID().uuidString.prefix(6)).sock").path
    defer { unlink(path) }
    XCTAssertNil(AssistantLink.send(Data("{}".utf8), to: path))
    XCTAssertTrue(AssistantLink.listen(at: path) { tools.answer($0) })
    let data = await Task.detached {
      AssistantLink.send(Data(#"{"name":"list_projects"}"#.utf8), to: path)
    }.value
    let reply = try JSONDecoder().decode(AssistantReply.self, from: XCTUnwrap(data))
    XCTAssertFalse(reply.isError)
    XCTAssertTrue(reply.text.contains("Statistics exam"))
  }
}
