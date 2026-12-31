import XCTest

@testable import KronPal

@MainActor final class SyncTests: XCTestCase {
  private let work = SyncSource(
    id: "work", kind: .calendar, title: "Work", account: "iCloud", color: 0x0000ff)
  private let home = SyncSource(
    id: "home", kind: .calendar, title: "Home", account: "iCloud", color: 0xff9500)
  private let errands = SyncSource(
    id: "errands", kind: .reminders, title: "Errands", account: "iCloud", color: 0x34c759)

  private func make() -> (Store, FakeCalendarService) {
    let fake = FakeCalendarService()
    let store = Store(service: fake)
    fake.sources = [work, home, errands]
    fake.events = ["work", "home"].map {
      Appointment(
        title: $0, start: store.now, duration: 30, externalID: "event-" + $0, calendarID: $0)
    }
    fake.reminders = ["Milk", "Bread"].map {
      WorkItem(title: $0, touched: store.now, reminderID: $0, listID: "errands")
    }
    return (store, fake)
  }

  func testCalendarAndRemindersConnectSeparately() async {
    let (store, fake) = make()
    fake.denied = [.reminders]
    await store.connect(.calendar)
    XCTAssertTrue(store.syncErrors.isEmpty)
    XCTAssertEqual(store.data.events.count, 2)
    XCTAssertTrue(store.data.tasks.isEmpty)
    await store.connect(.reminders)
    XCTAssertNotNil(store.syncErrors[.reminders])
    XCTAssertFalse(store.connected(.reminders))
    XCTAssertTrue(store.connected(.calendar))
    fake.denied = []
    await store.connect(.reminders)
    XCTAssertNil(store.syncErrors[.reminders])
    store.disconnect(.calendar)
    await store.refreshConnection()
    XCTAssertTrue(store.data.events.isEmpty)
    XCTAssertEqual(store.data.tasks.count, 2)
  }

  func testARefreshOnlyClearsItsOwnError() async throws {
    let (store, fake) = make()
    fake.sources[1].isWritable = true
    await store.connect(.calendar)
    await store.connect(.reminders)
    let event = try XCTUnwrap(store.data.events.first { $0.calendarID == "home" })
    let task = try XCTUnwrap(store.data.tasks.first)
    fake.failure = CocoaError(.fileWriteUnknown)
    store.move(event, to: event.start + 900, length: 30)
    store.toggleDone(task)
    let failed = try XCTUnwrap(store.errorMessage)
    XCTAssertNotNil(store.syncErrors[.reminders])
    XCTAssertNil(store.syncErrors[.calendar], "It has nothing to do with loading events")
    await store.connect(.calendar)
    XCTAssertEqual(store.errorMessage, failed)
    XCTAssertNotNil(store.syncErrors[.reminders])
    fake.failure = nil
    await store.refreshConnection()
    XCTAssertEqual(store.errorMessage, failed, "The event is still not saved")
    XCTAssertTrue(store.syncErrors.isEmpty)
  }

  func testLostAccessIsShownAndKeepsWhatWasLoaded() async throws {
    let (store, fake) = make()
    fake.sources[1].isWritable = true
    await store.connect(.calendar)
    await store.connect(.reminders)
    let events = store.data.events
    fake.denied = [.calendar]
    fake.events = []
    await store.cameBack()
    XCTAssertEqual(store.noAccess, [.calendar])
    XCTAssertTrue(store.connected(.calendar))
    XCTAssertEqual(store.data.events, events)
    XCTAssertTrue(store.syncErrors.isEmpty, "The missing access says it all")
    // Also when the user tries it by hand, or the access goes away while loading.
    await store.connect(.calendar)
    await store.loadEvents()
    XCTAssertEqual(store.data.events, events)
    XCTAssertTrue(store.syncErrors.isEmpty)
    let event = try XCTUnwrap(events.first { $0.calendarID == "home" })
    XCTAssertNil(store.move(event, to: event.start + 900, length: 30))
    XCTAssertEqual(
      store.errorMessage, CalendarFailure.denied(.calendar).localizedDescription)
    store.toldNoAccess = [.calendar]
    fake.denied = []
    fake.events = [events[0]]
    await store.cameBack()
    XCTAssertTrue(store.noAccess.isEmpty)
    XCTAssertTrue(store.toldNoAccess.isEmpty, "Tells again when it happens again")
    XCTAssertEqual(store.data.events.map(\.title), [events[0].title])
    // Nothing changed, so nothing is loaded.
    fake.events = []
    await store.cameBack()
    XCTAssertEqual(store.data.events.count, 1)
    fake.denied = [.calendar]
    store.checkAccess()
    store.disconnect(.calendar)
    XCTAssertTrue(store.noAccess.isEmpty)
  }

  func testAccessLostWhileLoadingDeletesNothing() async {
    let (store, fake) = make()
    await store.connect(.reminders)
    let tasks = store.data.tasks
    fake.reminders = []
    fake.onAnswer = { fake.denied = [.reminders] }
    await store.refreshConnection()
    XCTAssertEqual(store.data.tasks, tasks)
    XCTAssertEqual(store.noAccess, [.reminders])
  }

  func testCompletionWithoutAccessIsSentLater() async throws {
    let (store, fake) = make()
    await store.connect(.reminders)
    let task = try XCTUnwrap(store.data.tasks.first { $0.title == "Milk" })
    fake.denied = [.reminders]
    await store.cameBack()
    store.toldNoAccess = [.reminders]
    store.toggleDone(task)
    XCTAssertTrue(fake.completions.isEmpty)
    XCTAssertEqual(store.noAccess, [.reminders])
    XCTAssertTrue(store.toldNoAccess.isEmpty)
    XCTAssertFalse(store.hasUnsent, "Nothing to try before there is access")
    fake.denied = []
    await store.cameBack()
    XCTAssertEqual(fake.completions, ["Milk": true])
    XCTAssertEqual(store.task(task.id)?.done, true)
  }

  func testExcludedCalendarStaysOut() async {
    let (store, fake) = make()
    store.data.events = [Appointment(title: "Local", start: store.now, duration: 30)]
    await store.connect(.calendar)
    store.setSynced(work, false)
    XCTAssertEqual(store.data.events.map(\.title), ["Local", "home"])
    // Calendars added later sync by default.
    fake.events.append(
      Appointment(
        title: "new", start: store.now, duration: 30, externalID: "new", calendarID: "new"))
    await store.refreshConnection()
    XCTAssertEqual(store.data.events.map(\.title), ["Local", "home", "new"])
    store.setSynced(work, true)
    await store.refreshConnection()
    XCTAssertEqual(store.data.events.count, 4)
  }

  func testPlanningASyncedReminderKeepsItsTitleAndDeadline() async throws {
    let (store, fake) = make()
    let project = Project(name: "Home", color: .blue)
    store.data.projects = [project]
    let parent = store.addTask("Groceries", projectID: project.id)
    fake.reminders[0].deadline = store.day(1)
    await store.connect(.reminders)
    let task = try XCTUnwrap(store.data.tasks.first { $0.reminderID == "Milk" })
    store.rename(task, "Tea")
    XCTAssertEqual(store.task(task.id), task)
    var draft = TaskDraft(task, store: store)
    draft.title = "Coffee"
    draft.due = false
    draft.projectID = project.id
    draft.groupID = project.groups[0].id
    draft.estimate = "45"
    draft.scheduled = true
    let saved = try XCTUnwrap(draft.save(in: store))
    XCTAssertEqual(saved.title, task.title)
    XCTAssertEqual(saved.deadline, task.deadline)
    XCTAssertEqual(saved.estimate, 45)
    XCTAssertEqual(saved.start, draft.start)
    XCTAssertEqual(saved.projectID, project.id)
    XCTAssertEqual(saved.groupID, draft.groupID)
    store.indent(saved)
    XCTAssertEqual(store.task(task.id)?.parentID, parent.id)
    store.toggleDone(saved)
    XCTAssertEqual(fake.completions["Milk"], true)
  }

  func testFailedCompletionIsKeptAndSentAgain() async throws {
    let (store, fake) = make()
    await store.connect(.reminders)
    let task = try XCTUnwrap(store.data.tasks.first { $0.title == "Milk" })
    fake.failure = CalendarFailure.missing
    store.toggleDone(task)
    XCTAssertNotNil(store.syncErrors[.reminders])
    let completed = try XCTUnwrap(store.task(task.id)?.completed)
    await store.refreshConnection()
    XCTAssertEqual(store.task(task.id)?.done, true)
    XCTAssertEqual(store.task(task.id)?.completed, completed)
    XCTAssertNotNil(store.syncErrors[.reminders], "Still not in Apple Reminders")
    XCTAssertTrue(store.hasUnsent)
    fake.failure = nil
    await store.refreshConnection()
    XCTAssertEqual(fake.completions, ["Milk": true])
    XCTAssertEqual(fake.completionDates["Milk"], completed, "Not when it was sent")
    XCTAssertEqual(store.task(task.id)?.done, true)
    XCTAssertNil(store.syncErrors[.reminders])
    XCTAssertFalse(store.hasUnsent)
    // From now on Apple Reminders decides again.
    await store.refreshConnection()
    XCTAssertEqual(store.task(task.id)?.done, false)
  }

  func testUndoWorksAfterALateCompletion() async throws {
    var instant = Date(timeIntervalSince1970: 1_800_000_000)
    let fake = make().1
    let store = Store(clock: AppClock { instant }, service: fake)
    await store.connect(.reminders)
    let task = try XCTUnwrap(store.data.tasks.first { $0.title == "Milk" })
    fake.failure = CalendarFailure.missing
    store.toggleDone(task)
    fake.failure = nil
    instant += 600
    store.tick()
    await store.refreshConnection()
    // Apple Reminders has it with the time it was given.
    let i = try XCTUnwrap(fake.reminders.firstIndex { $0.reminderID == "Milk" })
    fake.reminders[i].setDone(true, at: fake.completionDates["Milk"] ?? instant)
    await store.refreshConnection()
    store.undo()
    XCTAssertEqual(store.task(task.id)?.done, false)
    XCTAssertEqual(fake.completions["Milk"], false)
  }

  func testFailedCompletionDoesNotFinishTheNextRound() async throws {
    let (store, fake) = make()
    fake.repeating = ["Milk"]
    fake.reminders[0].deadline = store.today
    await store.connect(.reminders)
    let task = try XCTUnwrap(store.data.tasks.first { $0.title == "Milk" })
    fake.failure = CalendarFailure.missing
    store.toggleDone(task)
    // Completed on the phone in the meantime.
    fake.failure = nil
    fake.reminders[0].deadline = store.day(7)
    await store.refreshConnection()
    XCTAssertTrue(fake.completions.isEmpty)
    XCTAssertFalse(store.hasUnsent)
    XCTAssertEqual(store.task(task.id)?.done, false)
    XCTAssertEqual(store.task(task.id)?.deadline, store.day(7))
    store.undo()
    store.redo()
    XCTAssertTrue(fake.completions.isEmpty, "Redo belongs to the last time")
    XCTAssertEqual(store.task(task.id)?.done, false)
  }

  func testOutdatedAnswersAreIgnored() async throws {
    let (store, fake) = make()
    await store.connect(.reminders)
    let task = try XCTUnwrap(store.data.tasks.first { $0.title == "Milk" })
    // Completed here while the reminders are being read.
    fake.onAnswer = {
      store.toggleDone(task)
      fake.reminders[0].setDone(true)
    }
    await store.refreshConnection()
    XCTAssertEqual(store.task(task.id)?.done, true)
    // A later refresh overtakes this one.
    fake.onAnswer = {
      fake.reminders[0].title = "Oat milk"
      await store.refreshConnection()
    }
    await store.refreshConnection()
    XCTAssertEqual(store.task(task.id)?.title, "Oat milk")
    // The same reminder has another ID on this device by then.
    fake.localIDs = ["old": "Milk"]
    fake.onAnswer = {
      fake.localIDs = ["new": "Milk"]
      await store.refreshConnection()
      fake.localIDs = ["old": "Milk"]
    }
    await store.refreshConnection()
    store.toggleDone(task)
    XCTAssertEqual(fake.completedLocalID, "new")
  }

  func testFreeEventsLeaveTheirTimeOpen() async throws {
    let folder = try temporaryFolder()
    let file = folder.appending(path: "kronpal.sqlite")
    let fake = FakeCalendarService()
    let store = Store(file: file, service: fake)
    let start = store.day(1) + 12 * 3600
    fake.sources = [work]
    fake.events = [
      Appointment(
        title: "Birthday", start: start, duration: 60, externalID: "a", calendarID: "work",
        details: EventDetails(isFree: true))
    ]
    await store.connect(.calendar)
    XCTAssertTrue(store.isFree(start, 30))
    XCTAssertEqual(store.capacity(on: start).minutes, 0)
    XCTAssertEqual(store.free(on: start).count, 1)
    store.database?.close()
    let again = Store(file: file, service: fake)
    XCTAssertEqual(again.data.events, store.data.events)
    fake.events[0].details = nil
    await again.refreshConnection()
    XCTAssertFalse(again.isFree(start, 30))
    XCTAssertEqual(again.capacity(on: start).minutes, 60)
  }

  func testDueTimesAreShown() {
    let (store, _) = make()
    let day = store.addTask("Day", deadline: store.day(1))
    let time = store.addTask("Time", deadline: store.day(1) + 15 * 3600)
    XCTAssertNil(store.dueTime(day))
    XCTAssertEqual(store.dueTime(time), "15:00")
    XCTAssertEqual(store.deadlineLabel(time)?.hasSuffix(", 15:00"), true)
  }

  func testReminderDeadlinesAreGregorian() throws {
    let berlin = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
    let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
    func date(_ text: String) throws -> Date {
      try Date(text, strategy: .iso8601)
    }
    var due = DateComponents(year: 2026, month: 12, day: 24)
    let midnight = try date("2026-12-23T23:00:00Z")
    XCTAssertEqual(AppleCalendarService.deadline(due, in: berlin), midnight)
    // Only a day, so neither of these moves it.
    due.timeZone = tokyo
    due.calendar = Calendar(identifier: .buddhist)
    XCTAssertEqual(AppleCalendarService.deadline(due, in: berlin), midnight)
    (due.hour, due.minute) = (15, 30)
    XCTAssertEqual(AppleCalendarService.deadline(due, in: berlin), try date("2026-12-24T06:30:00Z"))
    due.timeZone = nil
    XCTAssertEqual(AppleCalendarService.deadline(due, in: berlin), try date("2026-12-24T14:30:00Z"))
    // There is no midnight in Cairo on this day.
    let cairo = try XCTUnwrap(TimeZone(identifier: "Africa/Cairo"))
    let spring = DateComponents(year: 2026, month: 4, day: 24)
    XCTAssertEqual(
      AppleCalendarService.deadline(spring, in: cairo), try date("2026-04-23T22:00:00Z"))
  }

  func testReturningReminderBringsItsNewTitle() async throws {
    let (store, fake) = make()
    await store.connect(.reminders)
    let task = try XCTUnwrap(store.data.tasks.first)
    store.update(task.id) { $0.start = store.now }
    let all = fake.reminders
    fake.reminders = []
    await store.refreshConnection()
    XCTAssertNil(try XCTUnwrap(store.task(task.id)).reminderID)
    fake.reminders = all
    fake.reminders[0].title = "Oat milk"
    fake.reminders[0].deadline = store.day(1)
    await store.refreshConnection()
    XCTAssertEqual(store.task(task.id)?.title, "Oat milk")
    XCTAssertEqual(store.task(task.id)?.deadline, store.day(1))
  }

  /// Apple keeps the finished one as a copy. Either of the two can go on under the old local ID.
  func testRepeatingReminderStartsOver() async throws {
    for (inKronPal, newLocalID) in [(true, true), (true, false), (false, true), (false, false)] {
      let (store, fake) = make()
      let now = store.now
      fake.reminders = [
        WorkItem(title: "Bins", deadline: store.today, touched: now, reminderID: "bins")
      ]
      fake.localIDs = ["one": "bins"]
      fake.repeating = ["bins"]
      await store.connect(.reminders)
      let task = store.data.tasks[0]
      let step = store.addTask("Paper", parentID: task.id)
      store.toggleDone(step)
      store.update(task.id) { $0.start = now }
      store.start(task)
      if inKronPal { store.complete() }
      // Only a later deadline, nothing is finished.
      if !inKronPal {
        fake.reminders[0].deadline = store.day(1)
        await store.refreshConnection()
        XCTAssertNotNil(store.task(task.id)?.start)
        XCTAssertNotNil(store.current)
      }
      let due = fake.reminders[0].deadline
      fake.reminders[0].deadline = store.day(7)
      fake.reminders.append(
        WorkItem(title: "Bins", deadline: due, done: true, touched: now, reminderID: "local:old"))
      fake.localIDs = newLocalID ? ["two": "bins", "one": "local:old"] : ["one": "bins", "two": "local:old"]
      await store.refreshConnection()
      let next = try XCTUnwrap(store.task(task.id))
      XCTAssertFalse(next.done)
      XCTAssertNil(next.start)
      XCTAssertEqual(next.deadline, store.day(7))
      XCTAssertEqual(next.reminderID, "bins")
      XCTAssertNil(store.current)
      XCTAssertTrue(store.finishedTimers.isEmpty, "The timer was for the last time")
      XCTAssertEqual(store.task(step.id)?.done, false)
      // It stays as it is until it is finished again.
      store.update(task.id) { $0.start = now }
      await store.refreshConnection()
      XCTAssertEqual(store.task(task.id)?.start, now)
    }
  }

  func testFinishingALookalikeKeepsThePlan() async throws {
    for list in ["errands", "other"] {
      let (store, fake) = make()
      func bins(_ id: String, _ list: String, done: Bool = false) -> WorkItem {
        WorkItem(
          title: "Bins", deadline: store.today, done: done, touched: store.now, reminderID: id,
          listID: list)
      }
      fake.reminders = [bins("mine", "errands"), bins("theirs", list)]
      fake.repeating = ["mine", "theirs"]
      await store.connect(.reminders)
      let task = try XCTUnwrap(store.data.tasks.first { $0.reminderID == "mine" })
      store.update(task.id) { $0.start = store.now }
      fake.reminders[0].deadline = store.day(1)
      fake.reminders[1].deadline = store.day(7)
      fake.reminders.append(bins("local:old", list, done: true))
      await store.refreshConnection()
      XCTAssertEqual(store.task(task.id)?.deadline, store.day(1))
      XCTAssertNotNil(store.task(task.id)?.start, list)
    }
  }

  func testReopeningAnOrdinaryReminderKeepsThePlan() async throws {
    let (store, fake) = make()
    fake.reminders[0].deadline = store.today
    await store.connect(.reminders)
    let task = try XCTUnwrap(store.data.tasks.first)
    store.update(task.id) { $0.start = store.now }
    store.data.left[task.id] = LeftTimer(planned: 1800, elapsed: 540, estimate: 30)
    fake.reminders[0].setDone(true)
    await store.refreshConnection()
    fake.reminders[0].setDone(false)
    fake.reminders[0].deadline = store.day(1)
    await store.refreshConnection()
    XCTAssertEqual(store.task(task.id)?.done, false)
    XCTAssertNotNil(store.task(task.id)?.start)
    store.start(task)
    XCTAssertEqual(store.remaining, 1800, accuracy: 1, "Finishing it there ends the countdown")
  }

  func testReminderEditsRespectTheCurrentListSetting() async throws {
    let (store, fake) = make()
    await store.connect(.reminders)
    let task = try XCTUnwrap(store.data.tasks.first)
    store.update(task.id) { $0.start = store.now }
    store.setSynced(errands, false)
    store.rename(task, "Tea")
    XCTAssertEqual(store.task(task.id)?.title, "Tea")
    var draft = TaskDraft(task, store: store)
    draft.due = true
    draft.deadline = store.day(1)
    XCTAssertEqual(draft.save(in: store)?.deadline, draft.deadline)
    store.setSynced(errands, true)
    fake.reminders[0].title = "Bread and milk"
    fake.reminders[0].deadline = store.day(2)
    await store.refreshConnection()
    let synced = try XCTUnwrap(store.task(task.id))
    store.undo()
    store.undo()
    XCTAssertEqual(store.task(task.id)?.title, synced.title)
    XCTAssertEqual(store.task(task.id)?.deadline, synced.deadline)
    draft.title = "Coffee"
    draft.save(in: store)
    XCTAssertEqual(store.task(task.id)?.title, synced.title)
    XCTAssertEqual(store.task(task.id)?.deadline, synced.deadline)
  }

  func testExcludedListKeepsPlannedRemindersLinked() async throws {
    let (store, fake) = make()
    await store.connect(.reminders)
    let milk = try XCTUnwrap(store.data.tasks.first { $0.title == "Milk" })
    store.update(milk.id) { $0.start = store.now }
    store.setSynced(errands, false)
    await store.refreshConnection()
    XCTAssertEqual(store.data.tasks.map(\.id), [milk.id])
    // Nothing is written to or read from a list that is off.
    store.toggleDone(milk)
    store.undo()
    fake.reminders[0].title = "Oat milk"
    await store.refreshConnection()
    XCTAssertTrue(fake.completions.isEmpty)
    XCTAssertEqual(store.task(milk.id)?.title, "Milk")
    store.setSynced(errands, true)
    await store.refreshConnection()
    XCTAssertEqual(store.data.tasks.map(\.title), ["Oat milk", "Bread"])
    XCTAssertEqual(store.data.tasks[0].id, milk.id)
    XCTAssertNotNil(store.data.tasks[0].start)
  }

  func testCompletionWaitsForItsList() async throws {
    // Turns off one list, or Apple Reminders as a whole.
    for whole in [false, true] {
      let (store, fake) = make()
      func turn(_ on: Bool) async {
        if whole {
          if on { await store.connect(.reminders) } else { store.disconnect(.reminders) }
        } else {
          store.setSynced(errands, on)
          await store.refreshConnection()
        }
      }
      await store.connect(.reminders)
      let milk = try XCTUnwrap(store.data.tasks.first { $0.title == "Milk" })
      let bread = try XCTUnwrap(store.data.tasks.first { $0.title == "Bread" })
      for task in [milk, bread] { store.update(task.id) { $0.start = store.now } }
      await turn(false)
      store.toggleDone(milk)
      let completed = try XCTUnwrap(store.task(milk.id)?.completed)
      // Its plan was all that kept it here.
      store.update(milk.id) { $0.start = nil }
      // Taken back here, and completed on the phone after that.
      store.toggleDone(bread)
      store.toggleDone(bread)
      fake.reminders[1].setDone(true)
      await store.refreshConnection()
      XCTAssertTrue(fake.completions.isEmpty)
      XCTAssertTrue(store.syncErrors.isEmpty)
      XCTAssertFalse(store.hasUnsent, "Coming back to KronPal does not need a refresh for this")
      await turn(true)
      XCTAssertEqual(fake.completions, ["Milk": true])
      XCTAssertEqual(fake.completionDates["Milk"], completed)
      XCTAssertEqual(store.task(milk.id)?.done, true)
      XCTAssertEqual(store.task(bread.id)?.done, true)
      XCTAssertNil(store.data.sync.unsent)
    }
  }

  func testFailedCompletionSurvivesTurningItsListOff() async throws {
    let (store, fake) = make()
    await store.connect(.reminders)
    let task = try XCTUnwrap(store.data.tasks.first { $0.title == "Milk" })
    fake.failure = CalendarFailure.missing
    store.toggleDone(task)
    fake.failure = nil
    store.setSynced(errands, false)
    await store.refreshConnection()
    XCTAssertTrue(fake.completions.isEmpty)
    store.setSynced(errands, true)
    await store.refreshConnection()
    XCTAssertEqual(fake.completions, ["Milk": true])
  }

  func testWaitingCompletionDoesNotFinishTheNextRound() async throws {
    let (store, fake) = make()
    fake.repeating = ["Milk"]
    fake.reminders[0].deadline = store.today
    await store.connect(.reminders)
    let task = try XCTUnwrap(store.data.tasks.first { $0.title == "Milk" })
    store.update(task.id) { $0.start = store.now }
    store.setSynced(errands, false)
    store.toggleDone(task)
    // Completed on the phone in the meantime.
    fake.reminders[0].deadline = store.day(7)
    await store.refreshConnection()
    store.setSynced(errands, true)
    await store.refreshConnection()
    XCTAssertTrue(fake.completions.isEmpty)
    XCTAssertEqual(store.task(task.id)?.done, false)
    XCTAssertEqual(store.task(task.id)?.deadline, store.day(7))
  }

  func testColorsFollowAppleUntilPicked() async throws {
    let (store, _) = make()
    await store.connect(.calendar)
    await store.connect(.reminders)
    XCTAssertEqual(store.color(store.data.events[1]).ink, Tone(rgb: home.color).ink)
    XCTAssertEqual(store.color(store.data.tasks[0]).ink, Tone(rgb: errands.color).ink)
    store.data.sync.colors = ["home": .teal, "errands": .pink]
    await store.refreshConnection()
    XCTAssertEqual(store.color(store.data.events[1]).ink, Hue.teal.ink)
    XCTAssertEqual(store.color(store.data.tasks[0]).ink, Hue.pink.ink)
    let project = Project(name: "House", color: .orange)
    store.data.projects = [project]
    store.assign(store.data.tasks[0], projectID: project.id, groupID: nil)
    XCTAssertEqual(store.color(store.data.tasks[0]).ink, Hue.orange.ink)
  }

  func testDarkColorsBecomeReadable() {
    for rgb in [0x000000, 0x0000ff, 0x5e2d00, 0x007aff, 0xffffff] {
      let (r, g, b) = Tone.readable(rgb)
      let ink = Tone.luminance([r, g, b])
      let tint = Tone.luminance([r * 0.3, g * 0.3, b * 0.3])
      XCTAssertGreaterThan((ink + 0.05) / (tint + 0.05), 4.5)
    }
  }

  func testPaletteAndCustomColors() throws {
    XCTAssertEqual(Hue.palette.count % ColorPalette.columns, 0)
    for (hue, rgb) in Hue.palette {
      // Swatches show exactly what the app uses.
      XCTAssertEqual(hue.ink, KP.rgb(rgb), hue.rawValue)
      XCTAssertFalse(hue.isCustom)
    }
    for rgb in [0x000000, 0xffffff, 0x808080, 0x123456, 0xff0001, 0x5e2d00, 0x00ff7f, 0xc39bff] {
      XCTAssertEqual(HSB(rgb: rgb).rgb, rgb)
      XCTAssertEqual(Hue(rgb: rgb).rgb, rgb)
      XCTAssertTrue(Hue(rgb: rgb).isCustom)
    }
    XCTAssertEqual(Hue.parse(" 12aBfF"), 0x12abff)
    for bad in ["", "#fff", "#12345g", "+12345", "#1234567"] { XCTAssertNil(Hue.parse(bad)) }
    // Colors saved by older versions are plain names.
    let saved = Data(##"["blue","#123456","unknown"]"##.utf8)
    let hues = try JSONDecoder().decode([Hue].self, from: saved)
    XCTAssertEqual(hues, [.blue, Hue(rgb: 0x123456), Hue(rawValue: "unknown")])
    XCTAssertEqual(hues[2].ink, Hue.blue.ink)
    XCTAssertEqual(try JSONEncoder().encode(hues), saved)
  }

}
