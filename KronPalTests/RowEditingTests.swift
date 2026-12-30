import XCTest

@testable import KronPal

/// Editing in a row without a window.
@MainActor final class RowEditingTests: XCTestCase {
  private final class Rows: RowEditing {
    let store: Store
    var inline: InlineEdit?
    var selected: UUID?
    init(_ store: Store) {
      self.store = store
      store.detailEditors[UUID()] = { [weak self] in self?.endDetails() }
    }
    var visibleRows: [UUID] { store.data.tasks.map(\.id) }
    var lastingRows: [UUID] { visibleRows.filter { $0 != leaving } }
    var leaving: UUID?
    func add(below task: WorkItem) { begin(store.beginDraft(in: nil)) }
    func nest(_ task: WorkItem, out: Bool) {}
  }

  /// Notes that are still being typed are all that makes these reminders worth keeping.
  func testTypedNotesKeepAReminder() async throws {
    let errands = SyncSource(
      id: "errands", kind: .reminders, title: "Errands", account: "", color: 0)
    for way in 0..<4 {
      let fake = FakeCalendarService()
      let store = Store(service: fake)
      fake.sources = [errands]
      fake.reminders = ["Milk", "Bread"].map {
        WorkItem(title: $0, touched: store.now, reminderID: $0, listID: "errands")
      }
      await store.connect(.reminders)
      let rows = Rows(store)
      let milk = try XCTUnwrap(store.data.tasks.first { $0.title == "Milk" })
      rows.edit(milk)
      XCTAssertEqual(rows.inline?.line, .notes)
      rows.inline?.notes = "Oat"
      switch way {
      case 0: store.disconnect(.reminders)
      case 1: store.setSynced(errands, false)
      case 2:
        fake.reminders.removeAll { $0.title == "Milk" }
        await store.refreshConnection()
      default:
        // Nothing goes away, so the typing goes on.
        fake.reminders[1].title = "Rolls"
        await store.refreshConnection()
        XCTAssertEqual(rows.inline?.notes, "Oat")
        rows.perform(.cancel, caret: nil)
      }
      XCTAssertNil(rows.inline)
      XCTAssertEqual(store.task(milk.id)?.notes, "Oat", "Way \(way)")
    }
  }
  func testDeletingFromTheCardKeepsWhatWasTyped() throws {
    let store = Store(service: FakeCalendarService())
    let task = store.addTask("A")
    let editor = TaskEditor()
    editor.open(TaskDraft(task, store: store), at: .row(task.id), in: store)
    editor.draft?.notes = "Typed"
    editor.delete(task, in: store)
    XCTAssertNil(store.task(task.id))
    store.undo()
    XCTAssertEqual(store.task(task.id)?.notes, "Typed")
  }
  func testReopeningAHabitLeavesTypedNotesAlone() throws {
    let store = Store(service: FakeCalendarService())
    let (habit, other) = (store.addTask("Clean"), store.addTask("Other"))
    store.setRhythm(habit.id, .standard)
    store.toggleDone(habit)
    XCTAssertTrue(store.ticked(habit))
    let rows = Rows(store)
    rows.edit(other)
    rows.inline?.notes = "Typed"
    store.toggleDone(habit)
    XCTAssertFalse(store.ticked(habit))
    XCTAssertEqual(store.task(other.id)?.notes, "Typed")
  }
  func testNotesLeaveANewerTitleAlone() throws {
    let store = Store(service: FakeCalendarService())
    let task = store.addTask("One\nTwo")
    let rows = Rows(store)
    rows.edit(task)
    rows.inline?.notes = "Typed"
    store.rename(task, "Newer")
    rows.endEditing()
    XCTAssertEqual(store.task(task.id)?.title, "Newer")
    XCTAssertEqual(store.task(task.id)?.notes, "Typed")
  }
  func testTimeAndTextAreOneStep() throws {
    let store = Store(service: FakeCalendarService())
    let task = store.addTask("A")
    let steps = store.history.undo.count
    let rows = Rows(store)
    rows.edit(task)
    rows.inline?.notes = "Typed"
    rows.inline?.draft = TaskDraft(task, store: store)
    rows.inline?.draft?.scheduled = true
    store.undo()
    XCTAssertEqual(store.task(task.id)?.notes, "")
    XCTAssertNil(store.task(task.id)?.start)
    XCTAssertEqual(store.history.undo.count, steps)
    store.redo()
    XCTAssertEqual(store.task(task.id)?.notes, "Typed")
    XCTAssertNotNil(store.task(task.id)?.start)
  }
  func testDeletingWithAKeySelectsTheNextTask() throws {
    let store = Store(service: FakeCalendarService())
    let a = store.addTask("A")
    let b = store.addTask("B")
    let child = store.addTask("Child", parentID: b.id)
    store.addTask("Grandchild", parentID: child.id)
    let c = store.addTask("C")
    let rows = Rows(store)
    rows.selected = b.id
    rows.removeWithKey(b)
    XCTAssertEqual(rows.selected, c.id, "Its subtasks are gone too")
    rows.removeWithKey(c)
    XCTAssertEqual(rows.selected, a.id, "Nothing is below, so the one above")
    rows.removeWithKey(a)
    XCTAssertNil(rows.selected)
    XCTAssertTrue(store.data.tasks.isEmpty)
  }
  func testDeletingWithAKeySkipsATaskThatIsAboutToLeave() {
    let store = Store(service: FakeCalendarService())
    let tasks = ["A", "B", "C"].map { store.addTask($0) }
    let rows = Rows(store)
    rows.leaving = tasks[1].id
    rows.removeWithKey(tasks[0])
    XCTAssertEqual(rows.selected, tasks[2].id)
    rows.removeWithKey(tasks[2])
    XCTAssertNil(rows.selected)
  }
  func testDeletingWhileTypingSelectsTheNextTask() throws {
    let store = Store(service: FakeCalendarService())
    let (a, b) = (store.addTask("A"), store.addTask("B"))
    let rows = Rows(store)
    rows.edit(a)
    rows.inline?.title = "Typed"
    rows.removeWithKey(a)
    XCTAssertNil(rows.inline)
    XCTAssertEqual(rows.selected, b.id)
    store.undo()
    XCTAssertEqual(store.task(a.id)?.title, "Typed")
    // A new task without a name goes away on its own.
    rows.begin(store.beginDraft(in: nil))
    rows.removeWithKey(try XCTUnwrap(store.task(rows.selected)))
    XCTAssertNil(store.draftID)
    XCTAssertEqual(rows.selected, b.id)
  }
  #if os(macOS)
    func testHoldingBackspaceDeletesOneTask() throws {
      let store = Store(service: FakeCalendarService())
      let tasks = ["A", "B", "C"].map { store.addTask($0) }
      let rows = Rows(store)
      rows.selected = tasks[0].id
      for isRepeat in [false, true, true] {
        let event = try XCTUnwrap(
          NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}",
            isARepeat: isRepeat, keyCode: 51))
        XCTAssertTrue(rows.press(event))
      }
      XCTAssertEqual(store.data.tasks.map(\.title), ["B", "C"])
      XCTAssertEqual(rows.selected, tasks[1].id)
    }
  #endif
}
