import SwiftUI
import XCTest

@testable import KronPal

@MainActor final class FocusTests: XCTestCase {
  func testCaptionAcrossPauseAndOvertime() {
    var instant = Calendar.current.date(
      from: DateComponents(year: 2026, month: 12, day: 22, hour: 10))!
    let store = Store(clock: AppClock { instant }, service: FakeCalendarService())
    store.start(store.addTask("Write", estimate: 5))
    XCTAssertEqual(store.focusCaption, "until 10:05")
    store.pause()
    instant += 600
    store.tick()
    XCTAssertEqual(store.focusCaption, "Paused")
    XCTAssertEqual(store.timerText, "05:00")
    store.resume()
    instant += 310
    store.tick()
    XCTAssertEqual(store.focusCaption, "Overtime")
    XCTAssertEqual(store.timerText, "+00:10")
    XCTAssertEqual(store.fraction, 0)
  }

  func testSwitchingBackContinuesTheCountdown() throws {
    var instant = Date(timeIntervalSince1970: 1_798_000_000)
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    func open() -> Store {
      Store(
        clock: AppClock { instant }, file: url.appending(path: "test.sqlite"),
        service: FakeCalendarService())
    }
    var store = open()
    let other = store.addTask("Other")
    // Estimate, minutes spent, minutes left after coming back.
    for (estimate, spent, left) in [(40, 10, 40), (40, 11, 29), (10, 4, 10), (10, 5, 5)] {
      let task = store.addTask("Write", estimate: estimate)
      store.start(task)
      for _ in 0..<spent {
        instant += 60
        store.tick()
      }
      store.start(other)
      instant += 60
      store.start(task)
      XCTAssertEqual(store.remaining, Double(left) * 60, accuracy: 0.1, "\(spent) of \(estimate)")
      XCTAssertEqual(store.invested(task.id), Double(spent) * 60, accuracy: 0.1)
    }
    // Also after a restart, and with an estimate changed in between.
    let task = try XCTUnwrap(store.current)
    store.start(other)
    store.update(task.id) { $0.estimate = 30 }
    store.quit()
    store = open()
    store.start(task)
    XCTAssertEqual(store.remaining, 25 * 60, accuracy: 0.1)
    // Finishing it ends that round.
    store.start(other)
    store.toggleDone(task)
    store.toggleDone(task)
    store.start(task)
    XCTAssertEqual(store.remaining, 30 * 60, accuracy: 0.1)
  }

  func testFinishingLateStillOffersTodaysTasksInOrder() {
    var instant = Calendar.current.date(
      from: DateComponents(year: 2026, month: 12, day: 22, hour: 9))!
    let store = Store(clock: AppClock { instant }, service: FakeCalendarService())
    store.addTask("Yesterday", start: store.day(-1))
    let later = store.addTask("Later", start: instant + 7200)
    let second = store.addTask("Second", start: instant + 3900)
    let first = store.addTask("First", estimate: 5, start: instant + 3600)
    store.start(store.addTask("Write", estimate: 60, start: instant))
    for _ in 0..<13 {
      instant += 300
      store.tick()
    }
    store.complete()
    XCTAssertEqual(store.upcoming.map(\.id), [later.id])
    XCTAssertEqual(store.nextItems.map(\.id), [first.id, second.id, later.id])
    XCTAssertEqual(store.next?.id, first.id)
    store.start(first)
    XCTAssertEqual(store.next?.id, second.id)
    store.complete()
    store.toggleDone(second)
    XCTAssertEqual(store.next?.id, later.id)
  }

  func testLeaveAlertFindsEventBehindTasks() throws {
    let store = Store.demo()
    let event = Appointment(title: "Train", start: store.now + 1800, duration: 30)
    store.data.events = [
      Appointment(title: "Travel", start: store.now + 900, duration: 15, kind: .travel), event,
    ]
    store.addTask("Later", start: store.now + 300)
    XCTAssertEqual(store.pipRow, .leave)
    let late = store.addTask("Late", start: store.now - 300)
    XCTAssertEqual(store.pipRow, .leave)
    XCTAssertEqual(store.nextItems.prefix(2).map(\.id), [event.id, late.id])
    let item = try XCTUnwrap(store.next)
    XCTAssertEqual(item.id, event.id)
    XCTAssertEqual(store.pipDetail(item), "Leave in 15m")
    store.data.events[0].start -= 900
    store.data.events[0].duration = 30
    XCTAssertEqual(store.pipDetail(try XCTUnwrap(store.next)), "Leave now")
  }

  func testLeaveAlertFindsTheEarliestDeparture() throws {
    let midnight = Calendar.current.startOfDay(for: Store.demo().now)
    let instant = midnight - 600
    let store = Store(clock: AppClock { instant }, service: FakeCalendarService())
    let train = Appointment(title: "Train", start: midnight + 1200, duration: 30)
    store.data.events = [
      Appointment(title: "Call", start: midnight + 600, duration: 5),
      Appointment(title: "Travel", start: midnight - 600, duration: 30, kind: .travel), train,
    ]
    XCTAssertEqual(store.pipRow, .leave)
    let item = try XCTUnwrap(store.next)
    XCTAssertEqual(item.id, train.id)
    XCTAssertEqual(store.pipDetail(item), "Leave now")
    XCTAssertEqual(Set(store.nextItems.map(\.id)).count, store.nextItems.count)
  }

  func testNextSkipsTheStepsOfTheFocusedTask() {
    let day = Calendar.current.startOfDay(for: Store.demo().now)
    let store = Store(clock: AppClock { day + 900 }, service: FakeCalendarService())
    let parent = store.addTask("Trip", estimate: 90, start: day - 1800)
    let step = store.addTask("Pack", parentID: parent.id, start: day)
    // The parent started yesterday, so its step is what is left of today.
    XCTAssertEqual(store.next?.id, step.id)
    let middle = store.addTask("Middle", parentID: parent.id)
    let inner = store.addTask("Inner", parentID: middle.id, estimate: 5, start: day + 60)
    XCTAssertEqual(store.stillOpen.map(\.id), [parent.id])
    store.update(inner.id) { $0.start = day + 7200 }
    store.start(parent)
    XCTAssertNil(store.next)
  }

  func testReopeningBringsTheTimerBack() throws {
    var instant = Date(timeIntervalSince1970: 1_798_000_000)
    let store = Store(clock: AppClock { instant }, service: FakeCalendarService())
    let task = store.addTask("Write", estimate: 30)
    let habit = store.addTask("Practice", estimate: 30)
    store.setRhythm(habit.id, .on(Set(1...7)))
    func pass(_ minutes: Int) {
      for _ in 0..<minutes {
        instant += 60
        store.tick()
      }
    }
    for item in [task, habit] {
      store.start(item)
      store.adjust(5)
      pass(2)
      let reopen: [() -> Void] = [
        { store.undo() },
        {
          store.redo()
          XCTAssertNil(store.current)
          store.undo()
        },
        { store.task(item.id).map(store.toggleDone) },
      ]
      for (i, reopen) in reopen.enumerated() {
        if i != 1 { store.complete() }
        XCTAssertEqual(store.current == nil, i != 1)
        pass(1)
        reopen()
        XCTAssertEqual(store.current?.id, item.id, "\(item.title) \(i)")
        XCTAssertTrue(store.running)
        XCTAssertNil(store.lastCompleted)
      }
      // The pass with redo ran for a minute before it was finished again.
      XCTAssertEqual(store.remaining, 32 * 60, accuracy: 0.1)
      XCTAssertEqual(store.invested(item.id), 3 * 60, accuracy: 0.1)
      store.complete()
    }

    // Much later, it comes back paused.
    pass(10)
    try store.toggleDone(XCTUnwrap(store.task(task.id)))
    XCTAssertEqual(store.current?.id, task.id)
    XCTAssertFalse(store.running)
    XCTAssertEqual(store.remaining, 32 * 60, accuracy: 0.1)
    // It never replaces another timer, but continues once it is started.
    store.complete()
    let other = store.addTask("Other")
    store.start(other)
    try store.toggleDone(XCTUnwrap(store.task(task.id)))
    XCTAssertEqual(store.current?.id, other.id)
    store.start(task)
    XCTAssertEqual(store.remaining, 32 * 60, accuracy: 0.1)
  }

  func testUndoingAndRedoingAReopenedTask() throws {
    var instant = Date(timeIntervalSince1970: 1_798_000_000)
    for repeats in [false, true] {
      let store = Store(clock: AppClock { instant }, service: FakeCalendarService())
      let task = store.addTask("Practice", estimate: 30)
      if repeats { store.setRhythm(task.id, .on(Set(1...7))) }
      store.start(task)
      instant += 60
      store.complete()
      store.rename(store.addTask("Other"), "Another")
      try store.toggleDone(XCTUnwrap(store.task(task.id)))
      XCTAssertTrue(store.running)
      store.undo()
      XCTAssertNil(store.current, "Done again")
      store.redo()
      XCTAssertEqual(store.current?.id, task.id)
      XCTAssertTrue(store.running)
      XCTAssertEqual(store.remaining, 29 * 60, accuracy: 0.1)
    }
  }

  func testAnEarlierTimerDoesNotComeBackForAHabit() throws {
    var instant = Date(timeIntervalSince1970: 1_798_000_000)
    let store = Store(clock: AppClock { instant }, service: FakeCalendarService())
    let task = store.addTask("Practice")
    store.setRhythm(task.id, .on(Set(1...7)))
    store.start(task)
    instant += 60
    store.complete()
    instant += 86_400
    store.tick()
    for _ in 0..<2 { try store.toggleDone(XCTUnwrap(store.task(task.id))) }
    XCTAssertNil(store.current)
    // Neither does it when the older day is taken back.
    store.start(task)
    instant += 60
    store.complete()
    instant += 86_400
    store.tick()
    store.undo()
    XCTAssertNil(store.current)
  }

  func testStepsFollowTheChosenOrderUntilTheTaskIsLeft() throws {
    let store = Store.demo()
    let task = try XCTUnwrap(store.current)
    func title() -> String? { store.steps?.next?.title }
    XCTAssertEqual(title(), "List key formulas")
    XCTAssertEqual(store.steps?.done, 1)
    XCTAssertEqual(store.steps?.total, 3)

    let cards = try XCTUnwrap(store.children(task.id).last)
    store.shift(cards, -1)
    XCTAssertEqual(title(), "Make flashcards")
    store.undo()
    XCTAssertEqual(title(), "List key formulas")
    store.redo()
    XCTAssertEqual(
      store.children(task.id).map(\.title),
      ["Read sections 4.1–4.3", "Make flashcards", "List key formulas"])

    // A nested subtask comes before the one that holds it.
    store.addTask("Buy cards", parentID: cards.id)
    XCTAssertEqual(title(), "Buy cards")
    for expected in ["Buy cards", "Make flashcards", "List key formulas"] {
      XCTAssertEqual(title(), expected)
      store.completeStep()
      XCTAssertEqual(store.current?.id, task.id)
    }
    XCTAssertNil(title())
    XCTAssertEqual(store.steps?.done, 4)
    store.completeStep()
    XCTAssertNil(store.current)
    XCTAssertEqual(store.lastCompleted?.id, task.id)
  }

  func testPickedStepComesFirstThenTheOrderContinues() throws {
    let store = Store.demo()
    let task = try XCTUnwrap(store.current)
    let cards = try XCTUnwrap(store.children(task.id).last)
    let order = store.children(task.id).map(\.id)
    store.pickStep(cards)
    XCTAssertEqual(store.steps?.next?.id, cards.id)
    XCTAssertEqual(store.children(task.id).map(\.id), order)
    let saved = try JSONDecoder().decode(Journal.self, from: JSONEncoder().encode(store.data))
    XCTAssertEqual(saved.session?.stepID, cards.id)
    store.completeStep()
    XCTAssertEqual(store.steps?.next?.title, "List key formulas")
    store.completeStep()
    XCTAssertNil(store.steps?.next)
    // Sessions saved before picking existed still load.
    let old = Data(#"{"taskID":"\#(task.id)","planned":60,"elapsed":0}"#.utf8)
    XCTAssertNil(try JSONDecoder().decode(Session.self, from: old).stepID)
  }

  func testReorderStaysAmongSiblings() throws {
    let store = Store(service: FakeCalendarService())
    let a = store.addTask("A")
    let b = store.addTask("B")
    let c = store.addTask("C")
    let child = store.addTask("Child", parentID: a.id)
    func roots() -> [String] { store.siblings(a).map(\.title) }
    store.reorder(a.id, to: c.id)
    XCTAssertEqual(roots(), ["B", "C", "A"])
    store.reorder(a.id, to: b.id)
    XCTAssertEqual(roots(), ["A", "B", "C"])
    store.reorder(child.id, to: b.id)
    XCTAssertEqual(roots(), ["A", "B", "C"])
    XCTAssertEqual(store.task(child.id)?.parentID, a.id)
    XCTAssertNil(store.neighbor(a, -1))
  }

  func testPipRowFollowsWhatMattersNow() {
    var instant = Calendar.current.date(
      from: DateComponents(year: 2026, month: 12, day: 22, hour: 10))!
    let start = instant
    let store = Store(clock: AppClock { instant }, service: FakeCalendarService())
    store.start(store.addTask("Write", estimate: 30))
    XCTAssertEqual(store.pipRow, .next)
    let event = Appointment(title: "Dentist", start: start + 5400, duration: 60)
    store.data.events = [
      Appointment(title: "Travel", start: start + 4200, duration: 20, kind: .travel), event,
    ]
    func advance(to minute: Double) {
      // Small steps, so the gap is not taken for sleep.
      while instant < start + minute * 60 {
        instant += 60
        store.tick()
      }
    }
    XCTAssertEqual(store.pipDetail(.event(event)), "Leave at 11:10")
    advance(to: 31)
    XCTAssertEqual(store.pipRow, .overtime)
    XCTAssertEqual(store.pipDetail(.event(event)), "Leave in 39m")
    advance(to: 55)
    XCTAssertEqual(store.pipRow, .leave)
    advance(to: 71)
    XCTAssertEqual(store.pipDetail(.event(event)), "Leave now")
    instant += 700
    store.tick()
    XCTAssertEqual(store.pipRow, .away)
  }

  #if os(macOS)
    func testPipKeepsItsSizeWithLongTitles() {
      let store = Store.demo()
      store.start(store.addTask(String(repeating: "Very long title ", count: 20), estimate: 600))
      for alarming in [false, true] {
        if alarming {
          store.extendFocus(0)
          store.checkAlarm()
          XCTAssertNotNil(store.alarm)
        }
        let pip = FocusPip()
        pip.setAlarming(alarming)
        let view = NSHostingView(rootView: PipView(pip: pip).environment(store))
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.fittingSize, FocusPip.full)
      }
    }

    func testPipWindowWorksWithRealClicksAndKeys() async throws {
      let store = Store.demo()
      let pip = FocusPip()
      var returned = false
      pip.open(store) { returned = true }
      defer { pip.close() }
      let panel = try XCTUnwrap(pip.panel)
      let full = FocusPip.withSteps

      func settle() async throws { try await Task.sleep(for: .milliseconds(250)) }
      func shot(_ name: String) throws {
        let view = try XCTUnwrap(panel.contentView)
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
      }
      func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws {
        // Points count from the top left, like the layout.
        let point = NSPoint(x: x, y: panel.frame.height - y)
        panel.sendEvent(
          try XCTUnwrap(
            NSEvent.mouseEvent(
              with: type, location: point, modifierFlags: [],
              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
              context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
      }
      func click(_ x: CGFloat, _ y: CGFloat) async throws {
        try mouse(.leftMouseDown, x, y)
        try mouse(.leftMouseUp, x, y)
        try await settle()
      }

      try await settle()
      XCTAssertTrue(panel.isVisible)
      XCTAssertEqual(panel.frame.size, full)
      try shot("1-rest")

      try await click(58, 54)
      XCTAssertFalse(store.running)
      XCTAssertFalse(panel.isKeyWindow, "A button must not take the keyboard")
      try shot("2-paused")
      try await click(58, 54)
      XCTAssertTrue(store.running)

      pip.hovering = true
      try await settle()
      try shot("3-hover")
      let planned = store.planned
      try await click(107, 181)
      XCTAssertEqual(store.planned, planned + 300)

      try await click(186, 181)
      XCTAssertTrue(pip.writing)
      let notes = store.data.notes.count
      let editor = try XCTUnwrap(panel.firstResponder as? NSTextView)
      editor.insertText("Buy tape", replacementRange: NSRange(location: NSNotFound, length: 0))
      try await settle()
      try shot("4-note")
      editor.insertNewline(nil)
      try await settle()
      XCTAssertEqual(store.data.notes.count, notes + 1)
      XCTAssertEqual(store.data.notes.last?.text, "Buy tape")
      XCTAssertFalse(pip.writing)
      XCTAssertFalse(panel.isKeyWindow)
      XCTAssertTrue(panel.isVisible)

      // The menu runs its own event loop, so it is read and answered from a timer.
      var titles: [String] = []
      var picked = false
      let observer = NotificationCenter.default.addObserver(
        forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil
      ) { note in
        nonisolated(unsafe) let object = note.object
        MainActor.assumeIsolated {
          guard let menu = object as? NSMenu else { return }
          let timer = Timer(timeInterval: 0.3, repeats: false) { _ in
            MainActor.assumeIsolated {
              titles = menu.items.map(\.title)
              let index = menu.indexOfItem(withTitle: "Make flashcards")
              if index >= 0 {
                menu.performActionForItem(at: index)
                picked = true
              }
              menu.cancelTracking()
            }
          }
          RunLoop.main.add(timer, forMode: .common)
        }
      }
      try await click(120, 135)
      try await settle()
      try await settle()
      NotificationCenter.default.removeObserver(observer)
      XCTAssertTrue(picked)
      XCTAssertEqual(Array(titles.prefix(2)), ["List key formulas", "Make flashcards"])
      XCTAssertTrue(titles.contains("Read sections 4.1–4.3"))
      XCTAssertEqual(store.steps?.next?.title, "Make flashcards")
      XCTAssertFalse(panel.isKeyWindow)
      try shot("4b-picked")
      store.pickStep(try XCTUnwrap(store.data.tasks.first { $0.title == "List key formulas" }))

      let corner = NSPoint(x: panel.frame.maxX, y: panel.frame.minY)
      pip.setSmall(true)
      try await settle()
      XCTAssertEqual(panel.frame.size, FocusPip.compact)
      XCTAssertEqual(NSPoint(x: panel.frame.maxX, y: panel.frame.minY), corner)
      try shot("5-small")
      pip.setSmall(false)

      try await settle()
      try await click(28, 135)
      XCTAssertEqual(store.steps?.next?.title, "Make flashcards")
      try shot("6-next-step")
      try await click(282, 181)
      XCTAssertNotNil(store.current)
      XCTAssertEqual(store.steps?.done, 3)
      pip.hovering = false
      try await settle()
      try shot("7-steps-done")
      pip.hovering = true
      try await settle()
      try await click(282, 181)
      XCTAssertNil(store.current)
      XCTAssertEqual(panel.frame.size, FocusPip.full)
      try shot("8-completed")

      try await click(287, 24)
      XCTAssertTrue(returned)
      XCTAssertFalse(pip.isOpen)
      XCTAssertFalse(panel.isVisible)
      XCTAssertEqual(store.screen, .focus)
    }

    func testScreensFitTheSmallestWindow() {
      let store = Store(service: FakeCalendarService())
      let title = String(repeating: "Very long title ", count: 40)
      let project = Project(name: title, color: .green, deadline: store.day(-10))
      store.data.projects = [project]
      store.data.inboxOrder = .untouched
      func check(_ name: String) {
        let size = CGSize(width: 848, height: 680)
        let screens: [(String, AnyView)] = [
          ("focus", AnyView(FocusScreen())), ("inbox", AnyView(InboxScreen())),
          ("project", AnyView(ProjectScreen(projectID: project.id))),
        ]
        for (screen, content) in screens {
          let fitted = NSHostingController(rootView: content.environment(store))
            .sizeThatFits(in: size)
          XCTAssertLessThanOrEqual(fitted.width, size.width, "\(screen) \(name)")
          XCTAssertLessThanOrEqual(fitted.height, size.height, "\(screen) \(name)")
        }
      }
      check("empty")
      for id in [project.id, nil] {
        let task = store.addTask(title, projectID: id)
        for _ in 0..<45 { store.addTask(title, parentID: task.id) }
        var parent = task
        for _ in 0..<5 { parent = store.addTask(title, parentID: parent.id) }
        store.start(task)
      }
      check("full")
    }
  #endif
}
