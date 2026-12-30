#if os(macOS)
  import SwiftUI
  import XCTest

  @testable import KronPal

  @MainActor final class FeedbackTests: XCTestCase {

    func testEverySoundPlays() throws {
      func check(_ sound: NSSound?, _ range: ClosedRange<Double>, _ name: String) throws {
        XCTAssertTrue(range.contains(try XCTUnwrap(sound, name).duration), name)
      }
      let cues =
        Chime.scale.indices.flatMap { [SoundCue.subtask($0), .task($0)] } + [.group, .project]
      for style in SoundStyle.allCases {
        for cue in cues { try check(style.sound(cue), 0.05...4, "\(style) \(cue)") }
      }
      for reminder in ReminderSound.allCases { try check(reminder.sound, 0.5...4, "\(reminder)") }
      for alarm in AlarmSound.allCases { try check(alarm.sound, 1...5, "\(alarm)") }
    }

    func testRemindersFollowFocusedTime() {
      var time = Date(timeIntervalSinceReferenceDate: 800_000_000)
      let store = Store(clock: AppClock { time }, service: FakeCalendarService())
      var count = 0
      store.onReminder = { count += 1 }
      func pass(_ minutes: Int) {
        for _ in 0..<minutes {
          time += 60
          store.tick()
        }
      }
      store.start(store.addTask("Task"))
      pass(20)
      XCTAssertEqual(count, 0, "Off by default")
      store.data.reminderInterval = 15
      pass(9)
      XCTAssertEqual(count, 0)
      pass(1)
      XCTAssertEqual(count, 1)
      pass(10)
      store.pause()
      pass(30)
      XCTAssertEqual(count, 1, "Silent while paused")
      store.resume()
      pass(4)
      XCTAssertEqual(count, 1)
      pass(1)
      XCTAssertEqual(count, 2)
      store.start(store.addTask("Other"))
      pass(14)
      XCTAssertEqual(count, 2, "A new task starts over")
      pass(1)
      XCTAssertEqual(count, 3)
    }

    func testFinishingAGroupAndThenTheProject() {
      let store = Store(service: FakeCalendarService())
      let groups = ["One", "Two"].map { TaskGroup(name: $0) }
      let project = Project(name: "Home", color: .orange, groups: groups)
      store.data.projects = [project]
      func add(_ group: Int, parent: UUID? = nil) -> WorkItem {
        store.addTask("T", projectID: project.id, groupID: groups[group].id, parentID: parent)
      }
      let (a, b, c) = (add(0), add(0), add(1))
      let step = add(0, parent: a.id)
      var heard: [Celebration.Milestone?] = []
      store.onComplete = { heard.append($1?.milestone) }
      for item in [step, a] { store.toggleDone(item) }
      store.start(b)
      store.complete()
      XCTAssertEqual(heard, [nil, nil, .group])
      XCTAssertEqual(store.celebration?.name, "One")
      XCTAssertEqual(store.celebration?.tasks, 2)
      store.undo()
      XCTAssertNil(store.celebration)
      store.toggleDone(c)
      XCTAssertEqual(heard.last, .some(nil), "A single task is not worth a celebration")
      store.toggleDone(b)
      XCTAssertEqual(heard.last, .project)
      XCTAssertEqual(store.celebration?.tasks, 3)
      store.toggleDone(b)
      XCTAssertNil(store.celebration, "Taking the tick back ends it")
      XCTAssertEqual(heard.count, 5, "and makes no sound")
    }

    func testDoneTasksKeepTheirPlaceThenLeaveTogether() async throws {
      let store = Store(service: FakeCalendarService())
      let all = ["A", "B", "C"].map { store.addTask($0) }
      let linger = DoneLinger()
      func titles() -> [String] {
        linger.rows(store.data.tasks.filter { !$0.done }, store: store) { $0 }.map(\.title)
      }
      func toggle(_ i: Int) throws {
        let task = try XCTUnwrap(store.task(all[i].id))
        linger.willToggle(task, at: i, detail: "Today", delay: .milliseconds(200))
        store.toggleDone(task)
      }
      try toggle(1)
      try toggle(0)
      XCTAssertEqual(titles(), ["A", "B", "C"])
      XCTAssertEqual(linger.detail(all[0].id), "Today")
      try toggle(0)
      XCTAssertEqual(titles(), ["A", "B", "C"], "Taking a tick back shows the task only once")
      for _ in 0..<100 where !linger.held.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
      XCTAssertEqual(titles(), ["A", "C"])
    }

    func testSidebarTimerShowsTheTickThenLeaves() async throws {
      let store = Store(service: FakeCalendarService())
      store.screen = .inbox
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 208, height: 120), styleMask: .borderless,
        backing: .buffered, defer: false)
      let view = NSHostingView(rootView: SidebarTimer().environment(store).frame(width: 208))
      window.contentView = view
      func height() -> CGFloat {
        view.layoutSubtreeIfNeeded()
        return view.fittingSize.height
      }
      XCTAssertEqual(height(), 0)
      store.start(store.addTask("Task"))
      try await Task.sleep(for: .milliseconds(100))
      let card = height()
      XCTAssertGreaterThan(card, 0)
      store.complete()
      try await Task.sleep(for: .milliseconds(500))
      XCTAssertEqual(height(), card, "The card keeps its size while it shows the tick")
      for _ in 0..<100 where height() > 0 { try await Task.sleep(for: .milliseconds(50)) }
      XCTAssertEqual(height(), 0)
    }

    /// The effects around the mark must not move the row.
    func testMarkKeepsItsSize() {
      func size(_ view: some View) -> CGSize { NSHostingView(rootView: view).fittingSize }
      let old = size(Image(systemName: "checkmark.circle.fill").font(.system(size: 16)))
      XCTAssertEqual(size(DoneMark(done: true, color: .white)), old)
      XCTAssertEqual(size(DoneMark(done: false, color: .white)), old)
    }
  }
#endif
