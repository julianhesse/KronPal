#if os(macOS)
  import SwiftUI
  import XCTest

  @testable import KronPal

  @MainActor final class FeedbackTests: XCTestCase {
    func testOnlyCompletingGivesFeedback() {
      let store = Store(service: FakeCalendarService())
      var heard: [String] = []
      store.onComplete = { task, _ in heard.append(task.title) }
      let task = store.addTask("Task")
      store.toggleDone(task)
      store.toggleDone(task)
      XCTAssertEqual(heard, ["Task"])
      store.start(task)
      store.complete()
      XCTAssertEqual(heard, ["Task", "Task"])
    }

    func testSoundSettingIsOnForOlderData() throws {
      var json = try XCTUnwrap(
        JSONSerialization.jsonObject(with: JSONEncoder().encode(Journal())) as? [String: Any])
      json["sounds"] = false
      func read() throws -> Bool {
        try JSONDecoder().decode(
          Journal.self, from: JSONSerialization.data(withJSONObject: json)
        ).sounds
      }
      XCTAssertFalse(try read())
      json["sounds"] = nil
      XCTAssertTrue(try read())
    }

    func testChimeIsPlayable() throws {
      let sound = try XCTUnwrap(NSSound(data: Chime.wav([0, 7])))
      XCTAssertEqual(sound.duration, 0.575, accuracy: 0.01)
    }

    func testEverySoundPlays() throws {
      let cues =
        Chime.scale.indices.flatMap { [SoundCue.subtask($0), .task($0)] } + [.group, .project]
      for style in SoundStyle.allCases {
        for cue in cues {
          let sound = try XCTUnwrap(style.sound(cue), "\(style) \(cue)")
          XCTAssertTrue(0.05...4 ~= sound.duration, "\(style) \(cue)")
        }
      }
    }

    func testUnknownSoundStyleFallsBack() throws {
      var json = try XCTUnwrap(
        JSONSerialization.jsonObject(with: JSONEncoder().encode(Journal())) as? [String: Any])
      for style in ["from the future", nil] {
        json["soundStyle"] = style
        let journal = try JSONDecoder().decode(
          Journal.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(journal.soundStyle, .marimba)
      }
    }

    func testReminderSoundsPlay() throws {
      for reminder in ReminderSound.allCases {
        let sound = try XCTUnwrap(reminder.sound, "\(reminder)")
        XCTAssertTrue(0.5...4 ~= sound.duration, "\(reminder)")
      }
    }

    func testReminderSettingsSurviveSavingAndOldData() throws {
      var journal = Journal()
      XCTAssertNil(journal.reminderInterval, "Off until asked for")
      journal.reminderInterval = 25
      journal.reminderSound = try XCTUnwrap(ReminderSound.allCases.last)
      let data = try JSONEncoder().encode(journal)
      let saved = try JSONDecoder().decode(Journal.self, from: data)
      XCTAssertEqual(saved.reminderInterval, 25)
      XCTAssertEqual(saved.reminderSound, journal.reminderSound)
      var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
      json["reminderInterval"] = nil
      json["reminderSound"] = nil
      let old = try JSONDecoder().decode(
        Journal.self, from: JSONSerialization.data(withJSONObject: json))
      XCTAssertNil(old.reminderInterval)
      XCTAssertEqual(old.reminderSound, .standard)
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
      for item in [step, a, b] { store.toggleDone(item) }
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

    /// The effects around the mark must not move the row.
    func testMarkKeepsItsSize() {
      func size(_ view: some View) -> CGSize { NSHostingView(rootView: view).fittingSize }
      let old = size(Image(systemName: "checkmark.circle.fill").font(.system(size: 16)))
      XCTAssertEqual(size(DoneMark(done: true, color: .white)), old)
      XCTAssertEqual(size(DoneMark(done: false, color: .white)), old)
    }
  }
#endif
