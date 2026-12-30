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
    XCTAssertEqual(store.task(planned.id).map(store.settled), false)
    XCTAssertEqual(store.inbox.split().open.first?.title, "Planned", "A step is still open")
    store.toggleDone(store.children(planned.id)[0])
    XCTAssertEqual(store.task(planned.id).map(store.settled), true)
    XCTAssertEqual(store.inbox.split().open.map(\.title), ["Due later", "Anytime"])
    XCTAssertEqual(store.inbox.split().done.map(\.title), ["Planned"])
  }
  func testDoneTasksAreSortedAsChosen() {
    let (store, _) = make()
    let start = Date(timeIntervalSince1970: 1_000_000)
    // Two finish times are not known.
    let tasks: [(String, Double?, Double)] = [
      ("Task 10", 20, 5), ("beta", nil, 0), ("Task 9", 30, 0), ("Alpha", nil, 60), ("task 1", 10, 30),
    ]
    for (name, time, spent) in tasks {
      let task = WorkItem(
        title: name, done: true, completed: time.map(start.addingTimeInterval), touched: start)
      store.data.tasks.append(task)
      if spent > 0 { store.data.log.append(Entry(taskID: task.id, day: start, seconds: spent)) }
    }
    let expected: [DoneOrder: [String]] = [
      .latest: ["Task 9", "Task 10", "task 1", "beta", "Alpha"],
      .earliest: ["task 1", "Task 10", "Task 9", "beta", "Alpha"],
      .name: ["Alpha", "beta", "task 1", "Task 9", "Task 10"],
      .time: ["Alpha", "task 1", "Task 10", "beta", "Task 9"],
      .original: ["Task 10", "beta", "Task 9", "Alpha", "task 1"],
    ]
    XCTAssertEqual(store.data.doneOrder, .latest)
    for order in DoneOrder.allCases {
      store.data.doneOrder = order
      XCTAssertEqual(store.sortedDone(store.data.tasks).map(\.title), expected[order], order.name)
    }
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
    store.data.tasks.removeAll { $0.id == a.id }
    XCTAssertEqual(
      store.inbox.split().open.map(\.title), ["D", "B"], "Visible without their parent")
  }
  private func titles(_ store: Store, _ order: TaskOrder, held: [UUID: Date] = [:]) -> [String] {
    let inbox = store.inbox
    return store.inboxSections(
      inbox.split(keeping: Set(held.keys)).open, in: inbox, by: order, held: held
    ).map { $0.title + ": " + $0.tasks.map(\.title).joined(separator: ", ") }
  }
  func testSortsByScheduleAndDeadline() {
    let (store, _) = make()
    func at(_ day: Int, _ hour: Double) -> Date { store.day(day).addingTimeInterval(hour * 3600) }
    for (name, date) in [
      ("Later", at(7, 9)), ("Week", at(6, 9)), ("Tomorrow", at(1, 9)), ("Evening", at(0, 20)),
      ("Morning", at(0, 0)), ("Yesterday", at(-1, 23)),
    ] {
      store.addTask(name, start: date)
      store.addTask(name + " due", deadline: date)
    }
    XCTAssertEqual(
      titles(store, .scheduled).dropLast(),
      [
        "Overdue: Yesterday", "Today: Morning, Evening", "Tomorrow: Tomorrow", "Next 7 days: Week",
        "Later: Later",
      ])
    XCTAssertTrue(titles(store, .scheduled).last!.hasPrefix("Not scheduled: Yesterday due, Morn"))
    XCTAssertEqual(titles(store, .deadline)[1], "Today: Morning due, Evening due")
    XCTAssertTrue(titles(store, .deadline).last!.hasPrefix("No deadline: Yesterday, Morning"))
    XCTAssertEqual(titles(store, .newest).count, 1)
  }
  func testOpenSubtasksDecideWhereATaskIsSorted() {
    let (store, _) = make()
    let task = store.addTask("Task", start: store.day(9))
    let step = store.addTask("Step", parentID: task.id, start: store.day(0))
    XCTAssertEqual(titles(store, .scheduled), ["Today: Task"])
    store.toggleDone(step)
    XCTAssertEqual(titles(store, .scheduled, held: [step.id: .now]), ["Today: Task"])
    XCTAssertEqual(titles(store, .scheduled), ["Later: Task"])
  }
  func testSortsByLongestUntouched() {
    let (store, _) = make()
    for (name, days) in [("New", 0), ("Old", -30), ("Older", -40), ("Middle", -10)] {
      store.addTask(name)
      store.data.tasks[store.data.tasks.count - 1].touched = store.day(days)
    }
    XCTAssertEqual(
      titles(store, .untouched),
      [
        "Three weeks or longer: Older, Old", "One to three weeks: Middle", "Less than a week: New",
      ])
    // Ticking a task off touches it, which must not move it away right under the pointer.
    let old = store.data.tasks[1]
    store.toggleDone(old)
    XCTAssertEqual(
      titles(store, .untouched, held: [old.id: old.touched]).first,
      "Three weeks or longer: Older, Old")
  }
  func testSortsByLengthAndList() {
    let (store, _) = make()
    store.data.sync.sources = [
      SyncSource(id: "a", kind: .reminders, title: "Errands", account: "iCloud", color: 0),
      SyncSource(id: "b", kind: .reminders, title: "Books", account: "iCloud", color: 0),
    ]
    for (name, minutes, list) in [
      ("Long", 90, "a"), ("Quick", 5, "b"), ("Hour", 60, "gone"), ("Own", 10, nil),
    ] as [(String, Int, String?)] {
      store.addTask(name, estimate: minutes)
      store.data.tasks[store.data.tasks.count - 1].listID = list
      store.data.tasks[store.data.tasks.count - 1].reminderID = list.map { $0 + name }
    }
    XCTAssertEqual(
      titles(store, .shortest),
      ["Up to 15 minutes: Quick, Own", "Up to an hour: Hour", "More than an hour: Long"])
    XCTAssertEqual(
      titles(store, .list),
      ["Books: Quick", "Errands: Long", "Other reminders: Hour", "Added in KronPal: Own"])
  }
  func testDetailSaysWhyATaskIsOverdue() {
    let (store, _) = make()
    let task = store.addTask("Task", start: store.day(1), deadline: store.day(-2))
    let due = store.deadlineLabel(task)!
    XCTAssertTrue(due.hasPrefix("Overdue since "))
    XCTAssertEqual(store.detail(task, by: .deadline), due)
    let planned = store.detail(task, by: .scheduled)!
    XCTAssertTrue(planned.hasPrefix("Tomorrow, 00:00") && planned.hasSuffix(due))
    XCTAssertTrue(store.detail(task, by: .untouched)!.hasSuffix(due))
  }
}
