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
  func testNotesCanBeEdited() {
    let store = Store(service: FakeCalendarService())
    store.addNote("Old")
    store.editNote(store.data.notes[0], "  New ")
    XCTAssertEqual(store.data.notes.map(\.text), ["New"])
    store.editNote(store.data.notes[0], " \n")
    XCTAssertEqual(store.data.notes.map(\.text), ["New"])
  }
  func testPlacingTasks() throws {
    let store = Store(service: FakeCalendarService())
    let project = Project(
      name: "P", color: .blue, groups: [TaskGroup(name: "One"), TaskGroup(name: "Two")])
    store.data.projects = [project]
    let (one, two) = (project.groups[0].id, project.groups[1].id)
    let a = store.addTask("A", projectID: project.id)
    let b = store.addTask("B", projectID: project.id)
    let c = store.addTask("C", projectID: project.id)
    let child = store.addTask("Child", parentID: a.id)
    func roots(_ group: UUID) -> [String] {
      store.data.tasks.filter { $0.groupID == group && $0.parentID == nil }.map(\.title)
    }
    // A change of order alone can be undone.
    store.place(c.id, at: DropMark(item: .task(a.id), edge: .top))
    XCTAssertEqual(roots(one), ["C", "A", "B"])
    store.undo()
    XCTAssertEqual(roots(one), ["A", "B", "C"])
    store.place(a.id, at: DropMark(item: .task(b.id), edge: .bottom))
    XCTAssertEqual(roots(one), ["B", "A", "C"])
    // Subtasks follow into the other group and back.
    store.place(a.id, at: DropMark(item: .group(two), edge: nil))
    XCTAssertEqual(roots(two), ["A"])
    XCTAssertEqual(store.task(child.id)?.groupID, two)
    XCTAssertEqual(store.task(child.id)?.parentID, a.id)
    store.undo()
    XCTAssertEqual(roots(one), ["B", "A", "C"])
    XCTAssertEqual(store.task(child.id)?.groupID, one)
    // Into a task, but never into its own subtasks. Dropping in place changes nothing.
    let steps = store.history.undo.count
    XCTAssertFalse(store.place(a.id, at: DropMark(item: .task(child.id), edge: nil)))
    XCTAssertFalse(store.place(a.id, at: DropMark(item: .task(a.id), edge: .top)))
    XCTAssertFalse(store.place(a.id, at: DropMark(item: .task(b.id), edge: .bottom)))
    XCTAssertEqual(store.history.undo.count, steps)
    store.place(b.id, at: DropMark(item: .task(a.id), edge: nil))
    XCTAssertEqual(store.children(a.id).map(\.title), ["Child", "B"])
  }
  func testDroppingBelowTheLastSubtaskPicksTheLevelSideways() {
    let store = Store(service: FakeCalendarService())
    let project = Project(name: "P", color: .blue)
    store.data.projects = [project]
    let moved = store.addTask("Moved", projectID: project.id)
    let last = store.addTask("Last", projectID: project.id)
    let first = store.addTask("First", parentID: last.id)
    let child = store.addTask("Child", parentID: last.id)
    let step = store.addTask("Step", parentID: child.id)
    func title(_ row: WorkItem, _ next: UUID?, _ depth: Int, _ shift: CGFloat = 0) -> String {
      store.predecessor(from: row, before: next, left: OutlineInset.left(depth) + shift).title
    }
    XCTAssertEqual(title(step, nil, 0), "Last")
    XCTAssertEqual(title(step, nil, 0, -200), "Last")
    XCTAssertEqual(title(step, nil, 1), "Child")
    XCTAssertEqual(title(step, nil, 0, 100), "Step")
    XCTAssertEqual(title(first, child.id, 0), "First", "More subtasks follow")
    let mark = DropMark(
      item: .task(store.predecessor(from: step, before: nil, left: OutlineInset.left(0)).id),
      edge: .bottom)
    XCTAssertTrue(store.place(moved.id, at: mark))
    XCTAssertNil(store.task(moved.id)?.parentID)
    XCTAssertEqual(store.roots(in: project.groups[0].id).map(\.title), ["Last", "Moved"])
  }
  func testScrollSpeedIsSavedAndDefaultsForOlderFiles() throws {
    var journal = Journal()
    journal.dragScrollSpeed = 1.75
    let data = try JSONEncoder().encode(journal)
    XCTAssertEqual(try JSONDecoder().decode(Journal.self, from: data).dragScrollSpeed, 1.75)
    var old = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    old["dragScrollSpeed"] = nil
    let file = try JSONSerialization.data(withJSONObject: old)
    XCTAssertEqual(try JSONDecoder().decode(Journal.self, from: file).dragScrollSpeed, 1)
  }
  func testMovingGroups() {
    let store = Store(service: FakeCalendarService())
    let groups = ["1", "2", "3"].map { TaskGroup(name: $0) }
    store.data.projects = [Project(name: "P", color: .blue, groups: groups)]
    store.moveGroup(groups[0].id, to: groups[2].id)
    XCTAssertEqual(store.data.projects[0].groups.map(\.name), ["2", "3", "1"])
    store.moveGroup(groups[2].id, to: groups[1].id)
    XCTAssertEqual(store.data.projects[0].groups.map(\.name), ["3", "2", "1"])
  }
  func testDoneTasksWithOpenSubtasksStayVisible() {
    let store = Store(service: FakeCalendarService())
    let parent = store.addTask("Parent")
    let child = store.addTask("Child", parentID: parent.id)
    store.toggleDone(parent)
    XCTAssertFalse(store.settled(store.task(parent.id)!))
    store.toggleDone(child)
    XCTAssertTrue(store.settled(store.task(parent.id)!))
  }
  func testNewTasksAreOneStepAndOnlySavedWhenFinished() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let store = Store(file: file, service: FakeCalendarService())
    let project = Project(name: "P", color: .blue)
    store.data.projects = [project]
    let a = store.addTask("A", projectID: project.id)
    store.addTask("B", projectID: project.id)
    store.addTask("Child", parentID: a.id)
    func saved() -> [String] {
      Store(file: file, service: FakeCalendarService()).data.tasks.map(\.title)
    }
    let id = store.beginDraft(in: project.id, at: DropMark(item: .task(a.id), edge: .bottom))
    store.change(id) { store.indent(store.task(id)!) }
    XCTAssertEqual(store.children(a.id).map(\.title), ["Child", ""], "It becomes the last one")
    XCTAssertEqual(saved(), ["A", "B", "Child"])
    XCTAssertFalse(store.canUndo)
    XCTAssertTrue(store.finishDraft("New"))
    XCTAssertEqual(store.children(a.id).map(\.title), ["Child", "New"])
    XCTAssertEqual(saved().sorted(), ["A", "B", "Child", "New"])
    XCTAssertEqual(store.history.undo.map(\.name), ["New Task"])
    store.undo()
    XCTAssertEqual(store.children(a.id).map(\.title), ["Child"])
    // Without a title nothing remains.
    _ = store.beginDraft(in: project.id, at: DropMark(item: .task(a.id), edge: .bottom))
    XCTAssertFalse(store.finishDraft(""))
    XCTAssertEqual(store.data.tasks.count, 3)
    XCTAssertFalse(store.canUndo)
  }
  func testDroppingDraftKeepsItsChildrenInPlaceThroughUndoAndRedo() {
    let store = Store(service: FakeCalendarService())
    let project = Project(name: "P", color: .blue)
    store.data.projects = [project]
    let parent = store.addTask("Parent", projectID: project.id)
    let a = store.addTask("A", parentID: parent.id)
    let b = store.addTask("B", parentID: parent.id)
    let c = store.addTask("C", parentID: parent.id)
    store.addTask("D", parentID: parent.id)
    store.addTask("Step", parentID: b.id)
    let draft = store.beginDraft(in: project.id, at: DropMark(item: .task(a.id), edge: .bottom))
    store.indent(b)
    store.indent(c)
    XCTAssertEqual(store.children(draft).map(\.title), ["B", "C"])
    store.finishDraft("")
    func check() {
      XCTAssertEqual(store.children(parent.id).map(\.title), ["A", "B", "C", "D"])
      XCTAssertEqual(store.children(b.id).map(\.title), ["Step"])
      XCTAssertNil(store.task(draft))
    }
    check()
    store.undo()
    check()
    store.redo()
    check()
  }
  func testUndoKeepsTheOrderWhileADraftIsOpen() {
    let store = Store(service: FakeCalendarService())
    let project = Project(name: "P", color: .blue)
    store.data.projects = [project]
    let a = store.addTask("A", projectID: project.id)
    let b = store.addTask("B", projectID: project.id)
    store.addTask("C", projectID: project.id)
    let draft = store.beginDraft(in: project.id, at: DropMark(item: .task(a.id), edge: .top))
    store.toggleDone(b)
    store.undo()
    XCTAssertEqual(store.data.tasks.map(\.title), ["", "A", "B", "C"])
    XCTAssertEqual(store.draftID, draft)
    store.finishDraft("")
    XCTAssertEqual(store.data.tasks.map(\.title), ["A", "B", "C"])
  }
  func testUndoDeletingAncestorDoesNotRestoreDraft() {
    let store = Store(service: FakeCalendarService())
    let project = Project(name: "P", color: .blue)
    store.data.projects = [project]
    let parent = store.addTask("Parent", projectID: project.id)
    let draft = store.beginDraft(in: project.id, at: DropMark(item: .task(parent.id), edge: nil))
    let child = store.addTask("Child", parentID: draft)
    store.delete(parent)
    XCTAssertNil(store.draftID)
    XCTAssertTrue(store.data.tasks.isEmpty)
    store.undo()
    XCTAssertEqual(store.data.tasks.map(\.title), ["Parent", "Child"])
    XCTAssertEqual(store.task(child.id)?.parentID, parent.id)
    store.redo()
    XCTAssertTrue(store.data.tasks.isEmpty)
  }
  func testUndoCreatingParentKeepsIndentedTaskVisible() {
    let store = Store(service: FakeCalendarService())
    let project = Project(name: "P", color: .blue)
    store.data.projects = [project]
    let task = store.addTask("Task", projectID: project.id)
    let draft = store.beginDraft(in: project.id, at: DropMark(item: .task(task.id), edge: .top))
    store.indent(task)
    store.finishDraft("Parent")
    store.undo()
    XCTAssertEqual(store.data.tasks.map(\.id), [task.id])
    XCTAssertNil(store.task(task.id)?.parentID)
    store.redo()
    XCTAssertEqual(store.children(draft).map(\.id), [task.id])
  }
  func testProjectShowsTaskWhileItsParentIsMissing() {
    let store = Store(service: FakeCalendarService())
    let project = Project(name: "P", color: .blue)
    store.data.projects = [project]
    let parent = store.addTask("Parent", projectID: project.id)
    let child = store.addTask("Child", parentID: parent.id)
    store.data.tasks.removeAll { $0.id == parent.id }
    let group = project.groups[0].id
    XCTAssertEqual(store.roots(in: group).map(\.id), [child.id])
    store.data.tasks.append(parent)
    XCTAssertEqual(store.roots(in: group).map(\.id), [parent.id])
    XCTAssertEqual(store.children(parent.id).map(\.id), [child.id])
    // Undoing a move after the parent goes away must not restore a dangling link.
    store.outdent(child)
    store.data.tasks.removeAll { $0.id == parent.id }
    store.undo()
    XCTAssertNil(store.task(child.id)?.parentID)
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
    store.undo()
    XCTAssertNotNil(store.task(parent.id))
    XCTAssertEqual(store.progress(p).total, 12)
  }
}

#if os(macOS)
  extension ProjectTests {
    func testDragScrollsNearTheEdgesOnly() throws {
      XCTAssertEqual(OutlineScroll.speed(at: 200, height: 400), 0)
      XCTAssertGreaterThan(
        OutlineScroll.speed(at: 395, height: 400), OutlineScroll.speed(at: 350, height: 400))
      XCTAssertLessThan(OutlineScroll.speed(at: 5, height: 400), 0)
      let scroll = OutlineScroll()
      func window(_ height: CGFloat) -> NSWindow {
        let window = NSWindow(
          contentRect: NSRect(x: 0, y: 0, width: 300, height: 400), styleMask: [.borderless],
          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
          rootView: ScrollView {
            Color.red.frame(height: height).background(OutlineScrollAnchor(scroll: scroll))
          })
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        return window
      }
      let long = window(1000)
      let clip = try XCTUnwrap(scroll.view?.enclosingScrollView?.contentView)
      let (top, middle, bottom) = (
        NSPoint(x: 150, y: 395), NSPoint(x: 150, y: 200), NSPoint(x: 150, y: 5)
      )
      scroll.advance(0.1, pointer: middle)
      XCTAssertEqual(clip.bounds.minY, 0)
      XCTAssertFalse(scroll.up)
      XCTAssertTrue(scroll.down)
      scroll.advance(0.1, pointer: bottom)
      XCTAssertGreaterThan(clip.bounds.minY, 40)
      XCTAssertTrue(scroll.up)
      let normal = clip.bounds.minY
      clip.scroll(to: .zero)
      scroll.advance(0.1, pointer: middle)
      scroll.factor = 2
      scroll.advance(0.1, pointer: bottom)
      XCTAssertEqual(clip.bounds.minY, normal * 2, accuracy: 1)
      for _ in 0..<20 { scroll.advance(0.1, pointer: bottom) }
      XCTAssertEqual(clip.bounds.minY, 600, accuracy: 1)
      XCTAssertFalse(scroll.down)
      for _ in 0..<20 { scroll.advance(0.1, pointer: top) }
      XCTAssertEqual(clip.bounds.minY, 0, accuracy: 1)
      long.close()
      let short = window(300)
      scroll.advance(0.1, pointer: bottom)
      XCTAssertFalse(scroll.up || scroll.down)
      short.close()
    }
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
