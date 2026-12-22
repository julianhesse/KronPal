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

  #if os(macOS)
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
