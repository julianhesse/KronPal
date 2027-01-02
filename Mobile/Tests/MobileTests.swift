import XCTest

@testable import KronPal_iPhone

@MainActor final class MobileTests: XCTestCase {
  private var instant = Calendar.current.date(
    from: DateComponents(year: 2026, month: 12, day: 22, hour: 10))!
  private func make() -> Store {
    Store(clock: AppClock { self.instant }, service: FakeCalendarService())
  }
  /// A store with an event at 11:00 that takes 20 minutes to get to.
  @discardableResult private func withDentist(_ store: Store) -> Appointment {
    let event = Appointment(title: "Dentist", start: instant + 3600, duration: 30)
    store.data.events = [
      event,
      Appointment(
        title: "Travel", start: instant + 2400, duration: 20, kind: .travel),
    ]
    return event
  }

  // MARK: Widgets

  func testSnapshotSaysTheSameAsTheApp() throws {
    let store = Store.demo()
    let file = try JSONEncoder().encode(PlanSnapshot(store))
    let snapshot = try JSONDecoder().decode(PlanSnapshot.self, from: file)
    let copy = snapshot.store(at: store.now.addingTimeInterval(-snapshot.ahead))
    XCTAssertEqual(copy.todayTasks.map(\.id), store.todayTasks.map(\.id))
    XCTAssertEqual(copy.nextEvent?.event.id, store.nextEvent?.event.id)
    XCTAssertEqual(copy.capacity(on: copy.today).minutes, store.capacity(on: store.today).minutes)
    XCTAssertEqual(copy.remaining, store.remaining, accuracy: 2)
    for project in store.activeProjects {
      XCTAssertEqual(
        copy.progress(project).invested, store.progress(project).invested, accuracy: 2)
    }
  }
  func testSnapshotLeavesPrivateTextOut() throws {
    let store = make()
    let task = store.addTask("Call")
    store.update(task.id) { $0.notes = "secret" }
    store.addNote("secret")
    let file = try JSONEncoder().encode(PlanSnapshot(store))
    XCTAssertFalse(String(decoding: file, as: UTF8.self).contains("secret"))
  }
  func testSnapshotLooksAhead() {
    let store = make()
    store.start(store.addTask("Write", estimate: 30))
    let snapshot = PlanSnapshot(store)
    // The system asks in real time, while this store has its own clock.
    let real = instant - snapshot.ahead
    XCTAssertEqual(snapshot.store(at: real + 600).remaining, 1200, accuracy: 1)
    XCTAssertNil(snapshot.store(at: real + 7200).awaySince)
  }

  // MARK: Buttons

  func testButtonsChangeThePlan() {
    let store = make()
    let (first, second) = (store.addTask("First", estimate: 30), store.addTask("Second"))
    store.perform(.start(first.id))
    XCTAssertEqual(store.current?.id, first.id)
    store.perform(.toggleTimer())
    XCTAssertFalse(store.running)
    store.perform(.pause())
    XCTAssertFalse(store.running, "Pausing twice must not start it")
    store.perform(.toggleTimer())
    instant += 2400
    // Ten minutes over. Five more count from now.
    store.perform(.adjust(5))
    XCTAssertEqual(store.remaining, 300, accuracy: 1)
    store.perform(.finish())
    XCTAssertEqual(store.task(first.id)?.done, true)
    store.perform(.toggleTask(second.id))
    XCTAssertEqual(store.task(second.id)?.done, true)
  }
  func testOldButtonsDoNothing() throws {
    let store = make()
    let (first, second) = (store.addTask("First", estimate: 30), store.addTask("Second"))
    store.start(first)
    let old = try XCTUnwrap(store.timerID)
    store.start(second)
    instant += 60
    for action: PlanAction in [
      .toggleTimer(old, pause: true), .pause(old), .finish(old), .adjust(5, old),
      .toggleTimer(pause: false), .toggleTask(first.id, done: true),
    ] { store.perform(action) }
    store.answer(NoticeKind.timeUp.rawValue, NoticeKind.Button.done.rawValue, about: old)
    store.answer(NoticeKind.timeUp.rawValue, NoticeKind.Button.more.rawValue)
    let event = withDentist(store)
    store.answer(
      NoticeKind.leave.rawValue, NoticeKind.Button.pause.rawValue, about: event.id, timer: old)
    store.answer(NoticeKind.leave.rawValue, NoticeKind.Button.pause.rawValue, about: UUID())
    XCTAssertTrue(store.running)
    XCTAssertEqual(store.current?.id, second.id)
    XCTAssertEqual(store.planned, 1800)
    XCTAssertEqual(store.task(first.id)?.done, false)
    store.answer(
      NoticeKind.timeUp.rawValue, NoticeKind.Button.done.rawValue, about: store.timerID)
    XCTAssertEqual(store.task(second.id)?.done, true)
  }

  // MARK: Live Activity

  func testLeavingTakesOverTenMinutesBefore() throws {
    let store = make()
    let event = withDentist(store)
    store.start(store.addTask("Write", estimate: 90))
    let state = try XCTUnwrap(TimerActivity.ContentState(store, ahead: 0, dismissedLeaves: []))
    let leave = store.leaveTime(event)
    XCTAssertLessThan(leave, event.start)
    XCTAssertEqual(state.phase(at: instant), .running)
    XCTAssertEqual(state.phase(at: leave - 601), .running)
    XCTAssertEqual(state.phase(at: leave - 600), .leave)
    XCTAssertEqual(state.stale(after: instant), leave - 600)
    // Once the event began, the timer is back.
    XCTAssertEqual(state.phase(at: event.start), .running)
    let dismissed = try XCTUnwrap(
      TimerActivity.ContentState(store, ahead: 0, dismissedLeaves: [event.id]))
    XCTAssertEqual(dismissed.phase(at: leave), .running)
  }
  func testFirstDepartureCountsAndNotTheFirstStart() {
    let store = make()
    let dentist = withDentist(store)
    // Online, so there is no way to it.
    let call = Appointment(title: "Call", start: instant + 2700, duration: 10)
    store.data.events.append(call)
    XCTAssertEqual(store.departures.map(\.event.id), [dentist.id, call.id])
    XCTAssertEqual(store.nextEvent?.leave, instant + 2400)
  }
  func testTimeThatEndsBeforeLeavingDoesNotHideIt() throws {
    let store = make()
    let event = withDentist(store)
    store.start(store.addTask("Write", estimate: 15))
    let state = try XCTUnwrap(TimerActivity.ContentState(store, ahead: 0, dismissedLeaves: []))
    XCTAssertTrue(state.endsUnseen)
    XCTAssertEqual(state.stale(after: instant), store.leaveTime(event) - 600)
  }
  func testLeavingBeforeMidnightForTomorrow() {
    let store = make()
    instant = store.day(1) - 300
    store.tick()
    store.data.events = [Appointment(title: "Train", start: store.day(1) + 120, duration: 30)]
    XCTAssertEqual(store.leavingSoon?.event.title, "Train")
  }
  func testActivityFollowsTheTimer() throws {
    let store = make()
    XCTAssertNil(TimerActivity.ContentState(store, ahead: 0, dismissedLeaves: []))
    let task = store.addTask("Write", estimate: 30)
    store.start(task)
    let state = try XCTUnwrap(TimerActivity.ContentState(store, ahead: 0, dismissedLeaves: []))
    XCTAssertEqual(state.stale(after: instant), instant + 1800)
    XCTAssertEqual(state.phase(at: instant + 1801), .overtime)
    instant += 60
    store.tick()
    XCTAssertTrue(
      try XCTUnwrap(TimerActivity.ContentState(store, ahead: 0, dismissedLeaves: []))
        .isSame(as: state), "Time alone is no reason to update")
    store.pause()
    let paused = try XCTUnwrap(TimerActivity.ContentState(store, ahead: 0, dismissedLeaves: []))
    XCTAssertFalse(paused.isSame(as: state))
    XCTAssertEqual(paused.phase(at: instant), .paused)
    store.complete()
    let done = try XCTUnwrap(TimerActivity.ContentState(store, ahead: 0, dismissedLeaves: []))
    XCTAssertEqual(done.phase(at: instant), .finished)
    XCTAssertEqual(done.focused, 1)
  }

  // MARK: Time away

  func testScreenOffIsNotAway() {
    let store = make()
    store.start(store.addTask("Write", estimate: 60))
    instant += 3000
    store.tick()
    XCTAssertNil(store.awaySince)
    XCTAssertEqual(store.remaining, 600, accuracy: 1)
  }
  func testLongOverAsksWhetherItWasWork() throws {
    let store = make()
    let begin = instant
    store.start(store.addTask("Write", estimate: 60))
    instant += 4 * 3600
    store.tick()
    XCTAssertEqual(try XCTUnwrap(store.awaySince), begin + 3600)
    store.resolveAway(worked: false)
    XCTAssertEqual(store.elapsed, 3600, accuracy: 1)
  }

  // MARK: Notifications

  func testNoticesForTimerAndLeaving() {
    let store = make()
    store.data.notifications = true
    let event = withDentist(store)
    store.start(store.addTask("Write", estimate: 30))
    let notices = store.mobileNotices
    XCTAssertEqual(notices.first { $0.id == "time-up" }?.date, instant + 1800)
    XCTAssertEqual(
      notices.first { $0.category == NoticeKind.leave.rawValue }?.date, store.leaveTime(event))
    store.answer(NoticeKind.leave.rawValue, NoticeKind.Button.pause.rawValue)
    XCTAssertFalse(store.running)
    XCTAssertNil(store.mobileNotices.first { $0.id == "time-up" })
  }
  func testButtonsOfTheTimeUpNotification() {
    let store = make()
    let task = store.addTask("Write", estimate: 30)
    store.start(task)
    instant += 1860
    store.answer(NoticeKind.timeUp.rawValue, NoticeKind.Button.more.rawValue)
    XCTAssertEqual(store.remaining, 300, accuracy: 1)
    instant += 360
    store.answer(NoticeKind.timeUp.rawValue, NoticeKind.Button.done.rawValue)
    XCTAssertEqual(store.task(task.id)?.done, true)
  }

  func testSnoozingMovesTheNotificationAndOutlivesTheApp() throws {
    let file = URL.temporaryDirectory.appending(path: UUID().uuidString + "/kronpal.sqlite")
    func open() -> Store {
      Store(clock: AppClock { self.instant }, file: file, service: FakeCalendarService())
    }
    let store = open()
    store.start(store.addTask("Write", estimate: 30))
    instant += 1801
    store.tick()
    store.checkAlarm()
    store.noticesChanged = false
    store.snoozeAlarm()
    XCTAssertTrue(store.noticesChanged)
    store.saveSilences(store.silences)
    store.save()
    let again = open()
    again.restoreSilences()
    XCTAssertEqual(again.mobileNotices.first { $0.id == "time-up" }?.date, instant + 300)
    again.checkAlarm()
    XCTAssertNil(again.alarm)
  }
  func testOneNotificationForTheSameMoment() {
    let store = make()
    store.data.notifications = true
    store.data.notifyEvents = 20
    withDentist(store)
    XCTAssertEqual(store.mobileNotices.map(\.title), ["Time to leave"])
    store.data.notifyEvents = 5
    XCTAssertEqual(store.mobileNotices.map(\.title), ["Time to leave", "Dentist"])
  }

  // MARK: iPhone and Apple Watch

  func testWatchGetsTheCalendarWithoutDetails() {
    let (phone, watch) = (make(), make())
    var event = Appointment(title: "Dentist", start: instant + 3600, duration: 30)
    event.externalID = "1"
    event.details = EventDetails(isFree: false)
    phone.data.events = [event, Appointment(title: "Own", start: instant, duration: 10)]
    watch.receive(phone.linkedCalendar)
    XCTAssertEqual(watch.data.events.map(\.title), ["Dentist"])
    XCTAssertNil(watch.data.events.first?.details)
    // One that is gone on the iPhone goes here as well.
    phone.data.events = []
    watch.receive(phone.linkedCalendar)
    XCTAssertEqual(watch.data.events.count, 0)
  }

  // MARK: Storage

  func testOpensTheDataOnceThatWorks() throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let file = folder.appending(path: "kronpal.sqlite")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("This is no database, but long enough to be checked as one.".utf8).write(to: file)
    let store = Store(clock: AppClock { self.instant }, file: file, service: FakeCalendarService())
    XCTAssertTrue(store.isBroken)
    XCTAssertNotNil(store.storageError)
    XCTAssertFalse(store.receive([]), "Nothing could be saved")
    try FileManager.default.removeItem(at: file)
    store.reopen()
    XCTAssertFalse(store.isBroken)
    XCTAssertNil(store.storageError)
    store.addTask("Write")
    let again = Store(clock: AppClock { self.instant }, file: file, service: FakeCalendarService())
    XCTAssertEqual(again.data.tasks.map(\.title), ["Write"])
  }
}
