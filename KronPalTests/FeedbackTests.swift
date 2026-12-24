#if os(macOS)
  import SwiftUI
  import XCTest

  @testable import KronPal

  @MainActor final class FeedbackTests: XCTestCase {
    func testOnlyCompletingGivesFeedback() {
      let store = Store(service: FakeCalendarService())
      var heard: [String] = []
      store.onComplete = { heard.append($0.title) }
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
