#if os(macOS)
  import SwiftUI
  import XCTest

  @testable import KronPal

  @MainActor final class DemoCalendarTests: XCTestCase {
    private func demo() async -> Store {
      let store = Store.demoWithCalendar()
      await store.refreshConnection()
      return store
    }
    /// The store loads again on its own after changing a series, which replaces any earlier load.
    private func reload(_ store: Store) async {
      try? await Task.sleep(for: .milliseconds(400))
      await store.refreshConnection()
    }
    private func times(_ title: String, in store: Store) -> [Date] {
      store.data.events.filter { $0.title == title }.map(\.start).sorted()
    }
    private func event(_ title: String, _ start: Date? = nil, in store: Store) throws -> Appointment {
      try XCTUnwrap(
        store.data.events.first { $0.title == title && (start == nil || $0.start == start) })
    }
    private func rename(_ event: Appointment, _ title: String, future: Bool, in store: Store) async {
      var draft = EventDraft(event)
      draft.title = title
      store.save(draft)
      store.answerEventQuestion(future: future)
      await reload(store)
    }

    /// A long name of any calendar must not push the other fields around.
    func testLongCalendarNamesKeepTheLayoutOfTheEditor() async throws {
      let store = await demo()
      let event = try event("Dentist appointment", in: store)
      func height() -> CGFloat {
        NSHostingView(
          rootView: EventEditor(place: .button, draft: EventDraft(event)).environment(store)
            .environment(TaskEditor())
        ).fittingSize.height
      }
      let long = height()
      for i in store.data.sync.sources.indices { store.data.sync.sources[i].title = "Uni" }
      XCTAssertEqual(long, height(), accuracy: 1)
    }
    func testChangingOneTimeOfASeries() async throws {
      let store = await demo()
      let before = times("Climbing", in: store)
      let moved = before[3].addingTimeInterval(3600)
      store.move(try event("Climbing", before[3], in: store), to: moved, length: 60)
      store.answerEventQuestion(future: false)
      await reload(store)
      var expected = before
      expected[3] = moved
      XCTAssertEqual(times("Climbing", in: store), expected)
      XCTAssertNil(try event("Climbing", moved, in: store).details?.repeats)
      store.undo()
      await reload(store)
      XCTAssertEqual(times("Climbing", in: store), before)
      store.redo()
      await reload(store)
      XCTAssertEqual(times("Climbing", in: store), expected)
    }
    func testChangingAllLaterTimesOfASeries() async throws {
      let store = await demo()
      let before = times("Climbing", in: store)
      await rename(
        try event("Climbing", before[3], in: store), "Bouldering", future: true, in: store)
      XCTAssertEqual(times("Climbing", in: store), Array(before.prefix(3)))
      XCTAssertEqual(times("Bouldering", in: store), Array(before.dropFirst(3)))
      // A rule with an end is one KronPal cannot name.
      XCTAssertEqual(try event("Climbing", in: store).details?.repeats, .custom)
      XCTAssertEqual(try event("Bouldering", in: store).details?.repeats, .week)
      store.delete(try event("Bouldering", before[5], in: store))
      store.answerEventQuestion(future: true)
      await reload(store)
      XCTAssertEqual(times("Bouldering", in: store), Array(before[3..<5]))
    }
    func testTheStoreLoadsAgainAfterChangingASeries() async throws {
      let store = await demo()
      let before = times("Climbing", in: store)
      var draft = EventDraft(try event("Climbing", before[3], in: store))
      draft.title = "Bouldering"
      store.save(draft)
      store.answerEventQuestion(future: true)
      for _ in 0..<40 where times("Bouldering", in: store).count < 2 {
        try await Task.sleep(for: .milliseconds(50))
      }
      XCTAssertEqual(times("Bouldering", in: store), Array(before.dropFirst(3)))
    }
    func testSplittingASeriesKeepsItsExceptionsAndItsEnd() async throws {
      let store = await demo()
      let before = times("Climbing", in: store)
      await rename(
        try event("Climbing", before[4], in: store), "Alone", future: false, in: store)
      store.delete(try event("Climbing", before[5], in: store))
      store.answerEventQuestion(future: false)
      await reload(store)
      await rename(
        try event("Climbing", before[7], in: store), "Last", future: true, in: store)
      await rename(
        try event("Climbing", before[2], in: store), "Middle", future: true, in: store)
      XCTAssertEqual(times("Climbing", in: store), Array(before[..<2]))
      XCTAssertEqual(times("Middle", in: store), [before[2], before[3], before[6]])
      XCTAssertEqual(times("Alone", in: store), [before[4]])
      XCTAssertEqual(times("Last", in: store), Array(before[7...]))
    }
    func testChangingOnlyTheFirstTime() async throws {
      let service = DemoCalendarService(today: Store.demoTime)
      let day = Store.demoTime
      let first = try service.save(
        Appointment(
          title: "Run", start: day, duration: 30, calendarID: "demo-personal",
          details: EventDetails(repeats: .day)), from: nil, future: false, keepingNewer: false
      ).after!
      // Exactly onto the second one.
      var moved = first
      moved.start = Calendar.current.date(byAdding: .day, value: 1, to: day)!
      _ = try service.save(moved, from: first, future: false, keepingNewer: false)
      let limit = Calendar.current.date(byAdding: .day, value: 3, to: day)!
      let runs = try await service.events(from: day, to: limit).1.filter { $0.title == "Run" }
      XCTAssertEqual(runs.map(\.start), [moved.start, moved.start, moved.start + 86400])
      XCTAssertEqual(Set(runs.prefix(2).map(\.externalID)).count, 2)
    }
    func testUndoingARepeatRuleKeepsEarlierSteps() async throws {
      let store = await demo()
      var draft = EventDraft(start: store.day(4), in: store)
      draft.title = "Yoga"
      var again = EventDraft(try XCTUnwrap(store.save(draft)))
      again.repeats = .week
      store.save(again)
      await reload(store)
      XCTAssertGreaterThan(times("Yoga", in: store).count, 40)
      store.undo()
      store.confirmSeriesUndo()
      await reload(store)
      XCTAssertEqual(times("Yoga", in: store).count, 1)
      store.undo()
      await reload(store)
      XCTAssertEqual(times("Yoga", in: store), [])
      store.redo()
      await reload(store)
      XCTAssertEqual(times("Yoga", in: store).count, 1)
      store.redo()
      await reload(store)
      XCTAssertGreaterThan(times("Yoga", in: store).count, 40)
      XCTAssertNil(store.errorMessage)
    }

    func testTimesFollowTheCalendar() async throws {
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
      func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
      }
      let service = DemoCalendarService(today: date(2026, 1, 1), calendar: calendar)
      func add(_ title: String, _ start: Date, _ repeats: EventRepeat, allDay: Bool = false) throws {
        _ = try service.save(
          Appointment(
            title: title, start: start, duration: allDay ? 1439 : 60, allDay: allDay,
            calendarID: "demo-personal", details: EventDetails(repeats: repeats)),
          from: nil, future: false, keepingNewer: false)
      }
      func load(_ title: String, _ from: Date, _ to: Date) async throws -> [Appointment] {
        try await service.events(from: from, to: to).1.filter { $0.title == title }
      }
      try add("Rent", date(2026, 1, 31), .month)
      let rent = try await load("Rent", date(2026, 1, 1), date(2026, 6, 1))
      XCTAssertEqual(rent.map(\.start), [date(2026, 1, 31), date(2026, 3, 31), date(2026, 5, 31)])
      try add("Leap", date(2024, 2, 29), .year)
      let leap = try await load("Leap", date(2024, 1, 1), date(2029, 1, 1))
      XCTAssertEqual(leap.map(\.start), [date(2024, 2, 29), date(2028, 2, 29)])
      // The clocks change on March 29 and October 25.
      try add("Day", date(2026, 3, 1), .day, allDay: true)
      for (month, day, minutes) in [(3, 28, 1439), (3, 29, 1379), (10, 25, 1499)] {
        let start = date(2026, month, day)
        let days = try await load("Day", start, calendar.date(byAdding: .day, value: 1, to: start)!)
        XCTAssertEqual(days.map(\.start), [start])
        XCTAssertEqual(days.map(\.duration), [minutes])
      }
    }
    func testRefusesWhatAppleCalendarRefuses() async throws {
      let store = await demo()
      let all = try await store.service.events(from: store.day(-30), to: store.day(30)).1
      for title in ["Study group", "Christmas Day"] {
        let event = try event(title, in: store)
        var new = event
        new.title = "Changed"
        XCTAssertThrowsError(
          try store.service.save(new, from: event, future: false, keepingNewer: false))
        XCTAssertThrowsError(try store.service.delete(event, future: false, keepingNewer: false))
      }
      for calendar in [nil, "missing", "demo-list", "demo-holidays"] {
        let new = Appointment(title: "New", start: store.day(1), duration: 60, calendarID: calendar)
        XCTAssertThrowsError(
          try store.service.save(new, from: nil, future: false, keepingNewer: false))
      }
      let now = try await store.service.events(from: store.day(-30), to: store.day(30)).1
      XCTAssertEqual(now.map(\.externalID), all.map(\.externalID))
      XCTAssertEqual(now.map(\.title), all.map(\.title))
    }
    func testANewRuleIsForAllLaterTimes() async throws {
      let store = await demo()
      let before = times("Climbing", in: store)
      let event = try event("Climbing", before[2], in: store)
      var new = event
      new.details?.repeats = .day
      _ = try store.service.save(new, from: event, future: false, keepingNewer: false)
      await store.refreshConnection()
      let now = times("Climbing", in: store)
      XCTAssertEqual(Array(now.prefix(3)), Array(before.prefix(3)))
      XCTAssertEqual(now[3], store.calendar.date(byAdding: .day, value: 1, to: before[2]))
    }
    func testUndoLeavesWhatWasChangedInAppleCalendar() async throws {
      let store = await demo()
      var draft = EventDraft(try event("Dentist appointment", in: store))
      draft.title = "Dentist"
      let mine = try XCTUnwrap(store.save(draft))
      var theirs = mine
      theirs.title = "Dentist, Dr. Lee"
      _ = try store.service.save(theirs, from: mine, future: false, keepingNewer: false)
      store.undo()
      await reload(store)
      XCTAssertEqual(times("Dentist, Dr. Lee", in: store).count, 1)
    }
    func testCompletingAReminder() async throws {
      let store = await demo()
      func plants() throws -> WorkItem {
        try XCTUnwrap(store.data.tasks.first { $0.title == "Water the plants" })
      }
      for done in [true, false] {
        store.toggleDone(try plants())
        await store.refreshConnection()
        XCTAssertEqual(try plants().done, done)
        XCTAssertEqual(try plants().completed != nil, done)
      }
    }
  }
#endif
