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

  func testEventOfferIncludesTravel() {
    let store = Store.demo()
    store.complete()
    guard case .event(let event) = store.next else { return XCTFail("Missing appointment") }
    XCTAssertEqual(event.focusTime(store), "10:45–11:45 · Leave at 10:25")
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
      let title = String(repeating: "Very long title ", count: 20)
      store.start(store.addTask(title, estimate: 600))
      let view = NSHostingView(rootView: PipView(pip: FocusPip()).environment(store))
      view.layoutSubtreeIfNeeded()
      XCTAssertEqual(view.fittingSize, FocusPip.full)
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

    func testMinimumSizeWithLongTitlesAndSubtasks() {
      let store = Store.demo()
      let title = String(repeating: "Very long title ", count: 40)
      let task = store.addTask(title)
      for _ in 0..<45 { _ = store.addTask(title, parentID: task.id) }
      store.start(task)
      let view = NSHostingView(rootView: FocusScreen().environment(store))
      view.frame = NSRect(x: 0, y: 0, width: 848, height: 680)
      view.layoutSubtreeIfNeeded()
      XCTAssertLessThanOrEqual(view.fittingSize.width, 848)
      XCTAssertLessThanOrEqual(view.fittingSize.height, 680)
    }
  #endif
}
