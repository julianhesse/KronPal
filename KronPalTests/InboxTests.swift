import SwiftUI
import XCTest

@testable import KronPal

@MainActor final class InboxTests: XCTestCase {
  private func make() -> (Store, Project) {
    let store = Store(service: FakeCalendarService())
    let project = Project(
      name: "P", color: .blue, groups: [TaskGroup(name: "One"), TaskGroup(name: "Two")])
    store.data.projects = [project]
    return (store, project)
  }
  func testHoldsEveryTaskWithoutAProject() {
    let (store, project) = make()
    store.addTask("In a project", projectID: project.id)
    store.addTask("Anytime")
    // Neither of these shows up under Anytime today.
    store.addTask("Due later", deadline: store.day(9))
    let planned = store.addTask("Planned", start: store.day(3))
    store.addTask("Step", parentID: planned.id)
    XCTAssertEqual(store.inbox.split().open.map(\.title), ["Planned", "Due later", "Anytime"])
    store.toggleDone(planned)
    XCTAssertEqual(store.inbox.split().open.first?.title, "Planned", "A step is still open")
    store.toggleDone(store.children(planned.id)[0])
    XCTAssertEqual(store.inbox.split().open.map(\.title), ["Due later", "Anytime"])
    XCTAssertEqual(store.inbox.split().done.map(\.title), ["Planned"])
  }
  func testSubtaskWithoutItsParentStaysVisible() {
    let (store, _) = make()
    let parent = store.addTask("Parent")
    store.addTask("Orphan", parentID: parent.id)
    store.data.tasks.removeAll { $0.id == parent.id }
    XCTAssertEqual(store.inbox.split().open.map(\.title), ["Orphan"])
  }
  func testFilingMovesSubtasksAndCanBeUndone() {
    let (store, project) = make()
    let task = store.addTask("Task")
    let step = store.addTask("Step", parentID: task.id)
    store.file(task, projectID: project.id, groupID: project.groups[1].id)
    XCTAssertTrue(store.inbox.split().open.isEmpty)
    XCTAssertEqual(store.task(step.id)?.projectID, project.id)
    XCTAssertEqual(store.task(step.id)?.groupID, project.groups[1].id)
    XCTAssertEqual(store.task(step.id)?.parentID, task.id)
    XCTAssertEqual(store.undoTitle, "Undo Move")
    store.undo()
    XCTAssertEqual(store.inbox.split().open.map(\.id), [task.id])
    XCTAssertNil(store.task(step.id)?.projectID)
  }
  func testTickedOffTasksKeepTheirPlaceForAMoment() {
    let (store, project) = make()
    store.addTask("Older")
    let task = store.addTask("Task")
    let step = store.addTask("Step", parentID: task.id)
    store.addTask("Newer")
    store.toggleDone(task)
    // The last open subtask would otherwise take the whole task away right under the pointer.
    store.toggleDone(step)
    let kept = store.inbox.split(keeping: [step.id])
    XCTAssertEqual(kept.open.map(\.title), ["Newer", "Task", "Older"])
    XCTAssertTrue(kept.done.isEmpty)
    XCTAssertEqual(store.inbox.openCount, 2)
    // Moved away in that moment, it is gone at once.
    store.file(task, projectID: project.id, groupID: nil)
    XCTAssertEqual(
      store.inbox.split(keeping: [task.id, step.id]).open.map(\.title), ["Newer", "Older"])
  }
  func testNestedSubtasksFollowTheirParent() {
    let (store, _) = make()
    let a = store.addTask("A")
    let b = store.addTask("B", parentID: a.id)
    store.addTask("D", parentID: a.id)
    store.addTask("C", parentID: b.id)
    let rows = store.inbox.rows(of: a)
    XCTAssertEqual(rows.map(\.item.title), ["A", "B", "C", "D"])
    XCTAssertEqual(rows.map(\.depth), [0, 1, 2, 1])
  }
  func testThousandsOfDoneRemindersStayFast() {
    let tasks = (0..<5000).map { i in
      var task = WorkItem(title: "\(i)", touched: .now)
      task.done = true
      return task
    }
    let start = Date()
    XCTAssertEqual(Inbox(tasks).split().done.count, 5000)
    XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
  }
  #if os(macOS)
    func testLayoutFitsTheSmallestWindow() {
      let (store, _) = make()
      for title in ["", String(repeating: "Long title ", count: 60)] {
        if !title.isEmpty { store.addTask(title, parentID: store.addTask(title).id) }
        let size = NSHostingController(rootView: InboxScreen().environment(store))
          .sizeThatFits(in: CGSize(width: 848, height: 680))
        XCTAssertLessThanOrEqual(size.width, 848)
        XCTAssertLessThanOrEqual(size.height, 680)
      }
    }
  #endif
}
