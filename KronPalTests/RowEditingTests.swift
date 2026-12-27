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
}
