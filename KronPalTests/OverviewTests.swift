import XCTest

@testable import KronPal

@MainActor final class OverviewTests: XCTestCase {
  func testMondayFirstAndDay() {
    let store = Store.demo()
    let week = CalendarSpan.week.dates(store.now, calendar: store.calendar)
    XCTAssertEqual(week, (-1...5).map { store.day($0) })
    XCTAssertEqual(CalendarSpan.day.dates(store.now, calendar: store.calendar), [store.today])
    XCTAssertEqual(CalendarSpan.week.dates(store.day(5), calendar: store.calendar), week)
  }

  func testMonthBoundaries() {
    let calendar = Calendar(identifier: .gregorian)
    for month in 1...12 {
      let date = calendar.date(from: DateComponents(year: 2028, month: month, day: 15))!
      let dates = CalendarSpan.month.dates(date, calendar: calendar)
      XCTAssertEqual(dates.count % 7, 0)
      XCTAssertEqual(calendar.component(.weekday, from: dates[0]), 2)
      XCTAssertEqual(
        dates.filter { calendar.component(.month, from: $0) == month }.count,
        calendar.range(of: .day, in: .month, for: date)?.count)
    }
  }

  func testCreationAndValidation() throws {
    let store = Store.demo()
    store.data = Journal()
    var draft = OverviewDraft(task: nil, date: store.today)
    draft.title = "  "
    XCTAssertNil(draft.save(in: store))
    draft.title = String(repeating: "Long title ", count: 100)
    for value in ["", "-1", "0", "1.5", "abc"] {
      draft.minutes = value
      XCTAssertNil(draft.save(in: store))
    }
    XCTAssertTrue(store.data.tasks.isEmpty)
    draft.minutes = "10"
    let task = try XCTUnwrap(draft.save(in: store))
    XCTAssertEqual(task.estimate, 10)
    XCTAssertNil(task.start)
    XCTAssertEqual(store.anytime.count, 1)
    XCTAssertEqual(task.title, draft.name)
  }

  func testScheduleAndEdit() throws {
    let store = Store.demo()
    var draft = OverviewDraft(task: nil, date: store.day(1))
    draft.project = store.data.projects.first?.id
    draft.scheduled = true
    draft.title = "  New  "
    let task = try XCTUnwrap(draft.save(in: store))
    XCTAssertEqual(task.title, "New")
    XCTAssertEqual(task.projectID, draft.project)
    var edit = OverviewDraft(task: task, date: store.today)
    edit.date = store.day(2).addingTimeInterval(-300)
    edit.minutes = "10"
    edit.title = "Edited"
    let updated = try XCTUnwrap(edit.save(in: store))
    XCTAssertEqual(updated.id, task.id)
    XCTAssertEqual(updated.minutes, 10)
    XCTAssertEqual(updated.title, "Edited")
    for offset in 1...2 {
      XCTAssertTrue(store.agenda(on: store.day(offset)).contains { $0.id == task.id })
    }
  }

  func testTimeRangePadsMinutes() throws {
    let store = Store.demo()
    let start = try XCTUnwrap(
      store.calendar.date(bySettingHour: 9, minute: 5, second: 0, of: store.today))
    let work = store.addTask("Short", estimate: 10, start: start)
    XCTAssertEqual(store.timeRange(.task(work)), "09:05–09:15")
  }
}
