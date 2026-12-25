import SwiftUI
import XCTest

@testable import KronPal

@MainActor final class AlarmTests: XCTestCase {
  private var instant = Calendar.current.date(
    from: DateComponents(year: 2026, month: 12, day: 22, hour: 10))!
  private var rings = 0

  private func make() -> Store {
    rings = 0
    let store = Store(clock: AppClock { self.instant }, service: FakeCalendarService())
    store.onAlarm = { if $0 { self.rings += 1 } }
    return store
  }
  /// Second by second, like the app.
  private func pass(_ seconds: Int, _ store: Store) {
    for _ in 0..<seconds {
      instant += 1
      store.tick()
      store.checkAlarm()
    }
  }

  func testRingsWhenATaskIsDueAndRepeatsUntilStarted() {
    let store = make()
    let task = store.addTask("Write", start: instant + 60)
    pass(59, store)
    XCTAssertNil(store.alarm)
    pass(1, store)
    XCTAssertEqual(store.alarm?.taskID, task.id)
    XCTAssertEqual(store.alarmTitle, "Time to start")
    XCTAssertEqual(store.alarmDetail, "10:01–10:31")
    XCTAssertEqual(rings, 1)
    pass(59, store)
    XCTAssertEqual(rings, 1)
    pass(1, store)
    XCTAssertEqual(rings, 2, "Every minute by default")
    store.start(task)
    XCTAssertNil(store.alarm, "Gone at once")
    pass(300, store)
    XCTAssertEqual(rings, 2)
  }

  func testDelayCanBeChangedOrTurnedOff() {
    let store = make()
    store.addTask("Write", start: instant)
    store.data.alarmRepeat = 120
    pass(241, store)
    XCTAssertEqual(rings, 3)
    store.data.alarmRepeat = nil
    pass(600, store)
    XCTAssertEqual(rings, 3)
    XCTAssertNotNil(store.alarm, "Still shown")
    store.data.alarms = false
    pass(1, store)
    XCTAssertNil(store.alarm)
  }

  func testStopsRingingWhenNobodyIsThere() {
    let store = make()
    store.addTask("Write", estimate: 180, start: instant)
    pass(3600, store)
    XCTAssertEqual(rings, 30)
    XCTAssertNotNil(store.alarm)
  }

  func testSnoozeComesBackAndDismissDoesNot() {
    let store = make()
    let task = store.addTask("Write", estimate: 5, start: instant - 1790)
    pass(1, store)
    XCTAssertNotNil(store.alarm)
    store.snoozeAlarm()
    XCTAssertNil(store.alarm)
    pass(299, store)
    XCTAssertNil(store.alarm)
    pass(1, store)
    XCTAssertNotNil(store.alarm, "Also after its time is over")
    store.dismissAlarm()
    pass(600, store)
    XCTAssertNil(store.alarm)
    XCTAssertEqual(rings, 2)
    store.update(task.id) { $0.start = self.instant + 60 }
    pass(60, store)
    XCTAssertNotNil(store.alarm, "A new time is a new alarm")
  }

  func testOldTasksAndTasksAlreadyWorkedOnStaySilent() {
    let store = make()
    store.addTask("This morning", start: instant - 7200)
    let task = store.addTask("Write", estimate: 60, start: instant)
    store.start(task)
    pass(120, store)
    store.start(store.addTask("Urgent"))
    pass(120, store)
    XCTAssertNil(store.alarm)
    XCTAssertEqual(rings, 0)
  }

  func testTimeUpAndMoreTime() {
    let store = make()
    store.start(store.addTask("Write", estimate: 1))
    pass(59, store)
    XCTAssertNil(store.alarm)
    pass(1, store)
    XCTAssertEqual(store.alarmTitle, "Time is up")
    XCTAssertEqual(store.alarmDetail, "1m planned")
    pass(400, store)
    store.extendFocus(5)
    XCTAssertEqual(store.remaining, 300)
    XCTAssertNil(store.alarm)
    pass(299, store)
    XCTAssertNil(store.alarm)
    pass(1, store)
    XCTAssertNotNil(store.alarm)
    pass(400, store)
    store.adjust(5)
    XCTAssertNil(store.alarm)
    pass(120, store)
    XCTAssertNil(store.alarm, "Changing the plan answers it, even while it is still over")
  }

  func testPausingAndCompletingEndTheAlarm() {
    let store = make()
    store.start(store.addTask("Write", estimate: 1))
    pass(60, store)
    XCTAssertNotNil(store.alarm)
    store.pause()
    XCTAssertNil(store.alarm)
    store.resume()
    pass(1, store)
    XCTAssertNotNil(store.alarm)
    store.complete()
    XCTAssertNil(store.alarm)
  }

  func testADueTaskComesBeforeTheEndOfTheCurrentOne() {
    let store = make()
    store.start(store.addTask("Write", estimate: 1))
    let next = store.addTask("Call", start: instant + 60)
    pass(60, store)
    XCTAssertEqual(store.alarm?.taskID, next.id)
    store.dismissAlarm()
    pass(120, store)
    XCTAssertNil(store.alarm, "One answer is enough for both")
  }

  func testSettingsSurviveSavingAndOldData() throws {
    var journal = Journal()
    XCTAssertEqual(journal.alarmRepeat, 60)
    let format = DateFormat(.current)
    for delay in [nil, 300] {
      journal.alarmRepeat = delay
      journal.alarmSound = .prism
      journal.autoPip = false
      let coded = try JSONDecoder().decode(Journal.self, from: JSONEncoder().encode(journal))
      for saved in [coded, Journal(journal.rows(format), format)] {
        XCTAssertEqual(saved.alarmRepeat, delay)
        XCTAssertEqual(saved.alarmSound, .prism)
        XCTAssertFalse(saved.autoPip)
      }
    }
    XCTAssertEqual(Journal([:], format).alarmRepeat, 60)
  }

  func testStepsAreAddedTogetherAndUndoneTogether() {
    let store = make()
    let task = store.addTask("Write")
    store.start(task)
    XCTAssertNil(store.steps)
    store.addStep("  ", to: task)
    XCTAssertNil(store.steps)
    store.addSteps(["Open the file", " Write one line "], to: task)
    XCTAssertEqual(store.children(task.id).map(\.title), ["Open the file", "Write one line"])
    XCTAssertEqual(store.steps?.next?.title, "Open the file")
    store.undo()
    XCTAssertNil(store.steps)
  }

  func testIdeasKeepTheLanguageAndSkipKnownSteps() {
    func prompt(_ title: String) -> String {
      let task = WorkItem(title: title, touched: instant)
      return StepIdeas.prompt(task, project: "Home", steps: [])
    }
    XCTAssertTrue(prompt("Steuererklärung machen").contains("Write the steps in German."))
    XCTAssertTrue(prompt("Write the quarterly report").contains("Write the steps in English."))
    XCTAssertEqual(
      StepIdeas.cleaned(["Open it", " open IT", "", "Close it "], known: ["Close it"]),
      ["Open it"])
  }

  #if os(macOS)
    func testAlarmSoundsPlay() throws {
      for alarm in AlarmSound.allCases {
        let sound = try XCTUnwrap(alarm.sound, "\(alarm)")
        XCTAssertTrue(1...5 ~= sound.duration, "\(alarm)")
      }
    }

    func testPipOpensWhenLeavingAndClosesWhenComingBack() {
      let store = make()
      let pip = FocusPip()
      pip.appIsVisible = { false }
      defer { pip.close() }
      pip.leftApp(store)
      XCTAssertFalse(pip.isOpen, "Nothing in focus")
      store.start(store.addTask("Write"))
      pip.leftApp(store)
      XCTAssertTrue(pip.isOpen)
      pip.cameBack()
      XCTAssertFalse(pip.isOpen)

      pip.leftApp(store)
      pip.dismiss(store)
      pip.leftApp(store)
      XCTAssertFalse(pip.isOpen, "Closed by hand for this task")
      store.start(store.addTask("Other"))
      pip.leftApp(store)
      XCTAssertTrue(pip.isOpen)
      pip.close()

      pip.open(store) {}
      pip.cameBack()
      XCTAssertTrue(pip.isOpen, "Opened by hand")
      pip.close()
      store.data.autoPip = false
      pip.leftApp(store)
      XCTAssertFalse(pip.isOpen)
    }

    func testAlarmOpensPipAtFullSizeAndPutsItBack() {
      let store = make()
      store.data.autoPip = false
      let pip = FocusPip()
      pip.appIsVisible = { false }
      defer { pip.close() }
      pip.setSmall(true)
      store.start(store.addTask("Write", estimate: 1))
      pass(60, store)
      pip.alarmRang(store)
      XCTAssertTrue(pip.isOpen)
      XCTAssertEqual(pip.size, FocusPip.full)
      store.dismissAlarm()
      pip.setAlarming(false)
      XCTAssertFalse(pip.isOpen, "Only there for the alarm")
      XCTAssertTrue(pip.small)

      pip.appIsVisible = { true }
      store.extendFocus(1)
      pass(60, store)
      pip.alarmRang(store)
      XCTAssertFalse(pip.isOpen, "The app shows it itself")
    }

    func testAlarmFitsWithLongTitles() {
      let store = make()
      let long = String(repeating: "Very long title ", count: 20)
      store.addTask(long, start: instant)
      pass(1, store)
      let pip = FocusPip()
      pip.setAlarming(true)
      let view = NSHostingView(rootView: PipView(pip: pip).environment(store))
      view.layoutSubtreeIfNeeded()
      XCTAssertEqual(view.fittingSize, FocusPip.full)
    }
  #endif
}
