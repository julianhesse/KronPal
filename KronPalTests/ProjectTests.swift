import SwiftUI
import XCTest

@testable import KronPal

@MainActor final class ProjectTests: XCTestCase {
  func testProjectAndGroupChangesPreserveChildren() throws {
    let store = Store.demo()
    let p = store.data.projects[0]
    var edit = ProjectDraft(.project(p), store: store)
    edit.title = "  Long project  "
    edit.color = .orange
    edit.due = false
    edit.apply(to: p, store: store)
    let changed = try XCTUnwrap(store.project(p.id))
    XCTAssertEqual(changed.name, "Long project")
    XCTAssertEqual(changed.color, .orange)
    XCTAssertNil(store.progress(changed).pace)
    let ids = store.data.tasks.filter { $0.groupID == p.groups[0].id }.map(\.id)
    let count = store.progress(changed).total
    ProjectDraft(.remove(p.groups[0]), store: store).apply(to: changed, store: store)
    XCTAssertTrue(ids.allSatisfy { store.task($0)?.groupID == p.groups[1].id })
    XCTAssertEqual(store.progress(changed).total, count)
    XCTAssertEqual(store.children(try XCTUnwrap(store.current).id).count, 3)
  }
  func testTaskDraftAndSchedule() throws {
    let store = Store.demo()
    let p = store.data.projects[0]
    var draft = TaskDraft(start: store.day(1))
    draft.projectID = p.id
    draft.groupID = p.groups[1].id
    draft.title = "Write"
    draft.scheduled = true
    draft.start = store.day(1)
    draft.length = 20
    draft.estimate = "45"
    draft.due = true
    draft.deadline = store.day(-1)
    let task = try XCTUnwrap(draft.save(in: store))
    XCTAssertEqual(task.groupID, p.groups[1].id)
    XCTAssertEqual(task.minutes, 20)
    XCTAssertEqual(task.estimate, 45)
    XCTAssertEqual(task.start, store.day(1))
    XCTAssertTrue(store.overdue(task))
    var edit = TaskDraft(task, store: store)
    edit.title = "Rewrite"
    edit.scheduled = false
    edit.due = false
    edit.save(in: store)
    let result = try XCTUnwrap(store.task(task.id))
    XCTAssertEqual(result.title, "Rewrite")
    XCTAssertNil(result.start)
    XCTAssertNil(result.duration)
    XCTAssertNil(result.deadline)
  }
  func testFiveLevelsAndUndo() throws {
    let store = Store.demo()
    let p = store.data.projects[0]
    let root = store.addTask("Root", projectID: p.id)
    var parent = root
    for _ in 1...5 {
      parent = store.addTask(String(repeating: "Long name ", count: 50), parentID: parent.id)
    }
    store.outdent(parent)
    store.indent(parent)
    store.delete(root)
    XCTAssertNil(store.task(parent.id))
    store.undoDelete()
    XCTAssertNotNil(store.task(parent.id))
    XCTAssertEqual(store.progress(p).total, 12)
  }
}

#if os(macOS)
  extension ProjectTests {
    func testMinimumLayoutWithEmptyAndDeepProjects() {
      let store = Store(service: FakeCalendarService())
      let title = String(repeating: "A lengthy project title ", count: 40)
      let project = Project(name: title, color: .green)
      store.data.projects.append(project)
      for depth in [0, 5] {
        if depth > 0 {
          store.data.projects[0].deadline = store.day(-10)
          var parent = store.addTask(title, projectID: project.id)
          for _ in 0..<depth { parent = store.addTask(title, parentID: parent.id) }
        }
        let view = NSHostingView(rootView: ProjectScreen(projectID: project.id).environment(store))
        view.frame = NSRect(x: 0, y: 0, width: 848, height: 680)
        view.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(view.fittingSize.width, 848)
        XCTAssertLessThanOrEqual(view.fittingSize.height, 680)
      }
    }
  }
#endif
