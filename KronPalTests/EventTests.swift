import XCTest

@testable import KronPal

@MainActor final class EventTests: XCTestCase {
  private let fake = FakeCalendarService()
  private func make() async -> Store {
    fake.sources = [
      SyncSource(
        id: "holidays", kind: .calendar, title: "Holidays", account: "Other", color: 0,
        isWritable: false),
      SyncSource(
        id: "work", kind: .calendar, title: "Work", account: "iCloud", color: 0, isWritable: true),
      SyncSource(
        id: "home", kind: .calendar, title: "Home", account: "iCloud", color: 0, isWritable: true,
        isDefault: true),
    ]
    let store = Store(service: fake)
    await store.connect(.calendar)
    return store
  }
  private func add(
    _ title: String, _ store: Store, calendar: String = "home", details: EventDetails? = nil
  ) async -> Appointment {
    fake.events.append(
      Appointment(
        title: title, start: store.day(1) + 36000, duration: 60, externalID: title,
        calendarID: calendar, details: details))
    await store.refreshConnection()
    return store.data.events.first { $0.title == title }!
  }

  func testOnlyOwnEventsInWritableCalendarsCanChange() async {
    let store = await make()
    XCTAssertEqual(store.writableCalendars.map(\.id), ["work", "home"])
    XCTAssertEqual(store.defaultCalendar?.id, "home")
    let plain = await add("Gym", store)
    let guests = await add("Meeting", store, details: EventDetails(hasGuests: true))
    let holiday = await add("Easter", store, calendar: "holidays")
    XCTAssertEqual([plain, guests, holiday].map(store.canEdit), [true, false, false])
    store.setSynced(fake.sources[2], false)
    XCTAssertFalse(store.canEdit(plain))
    XCTAssertEqual(store.defaultCalendar?.id, "work")
  }

  func testCreateEditAndUndo() async throws {
    let store = await make()
    let start = store.day(1) + 36000
    var draft = EventDraft(start: start, in: store)
    XCTAssertNil(store.save(draft), "Nothing without a title")
    XCTAssertTrue(fake.events.isEmpty)
    draft.title = " Dentist "
    draft.location = "Main Street 1"
    draft.alert = 30
    let event = try XCTUnwrap(store.save(draft))
    XCTAssertEqual(event.title, "Dentist")
    XCTAssertEqual(event.calendarID, "home")
    XCTAssertEqual(
      event.details,
      EventDetails(
        timeZone: store.calendar.timeZone.identifier, location: "Main Street 1", alerts: [30]))
    XCTAssertEqual(store.data.events, [event])
    await store.refreshConnection()
    XCTAssertEqual(store.data.events, [event], "The same after loading it")

    let moved = try XCTUnwrap(store.move(event, to: start + 3600, length: 60))
    XCTAssertEqual(store.undoTitle, "Undo Move Event")
    var edit = EventDraft(moved)
    edit.title = "Doctor"
    edit.location = ""
    store.save(edit)
    XCTAssertEqual(fake.events.map(\.title), ["Doctor"])
    XCTAssertNil(fake.events[0].details?.location)
    XCTAssertEqual(store.undoTitle, "Undo Edit Event")
    store.save(EventDraft(store.data.events[0]))
    XCTAssertEqual(store.history.undo.count, 3, "Closing it without a change does nothing")

    store.undo()
    XCTAssertEqual(fake.events[0].title, "Dentist")
    XCTAssertEqual(fake.events[0].details?.location, "Main Street 1")
    store.undo()
    XCTAssertEqual(fake.events[0].start, start)
    store.undo()
    XCTAssertTrue(fake.events.isEmpty)
    XCTAssertTrue(store.data.events.isEmpty)
    // It comes back under a new ID, which the later steps have to follow.
    store.redo()
    store.redo()
    store.redo()
    XCTAssertEqual(fake.events.map(\.title), ["Doctor"])
    XCTAssertEqual(fake.events[0].start, start + 3600)
    XCTAssertNil(store.errorMessage)
    store.delete(store.data.events[0])
    XCTAssertTrue(fake.events.isEmpty)
    for _ in 0..<3 { store.undo() }
    XCTAssertEqual(fake.events.map(\.title), ["Dentist"])
    XCTAssertEqual(fake.events[0].start, start)
    XCTAssertNil(store.errorMessage)
    XCTAssertEqual(store.data.events.map(\.externalID), fake.events.map(\.externalID))
  }

  func testAllDayEvents() async throws {
    let store = await make()
    let start = store.day(1) + 36000
    var draft = EventDraft(start: start, in: store)
    draft.title = "Trip"
    draft.setAllDay(true, in: store)
    XCTAssertEqual(draft.lastDay(store.calendar), store.day(1))
    draft.setEnd(store.day(3), calendar: store.calendar)
    XCTAssertEqual(draft.lastDay(store.calendar), store.day(3))
    let event = try XCTUnwrap(store.save(draft))
    XCTAssertEqual(event.start, store.day(1))
    XCTAssertTrue(event.allDay)
    XCTAssertTrue((1...3).allSatisfy { store.agenda(on: store.day($0)).count == 1 })
    XCTAssertTrue(store.agenda(on: store.day(4)).isEmpty)
    var edit = EventDraft(event)
    XCTAssertEqual(edit.applied(store.calendar), event)
    edit.setAllDay(false, in: store)
    let timed = edit.applied(store.calendar)
    XCTAssertEqual(timed.duration, 60)
    XCTAssertEqual(timed.start, store.day(1) + Double(store.data.openMinute) * 60)
    // Midnight still belongs to the day before.
    draft = EventDraft(start: store.day(1) + 82800, in: store)
    draft.setAllDay(true, in: store)
    XCTAssertEqual(draft.lastDay(store.calendar), store.day(1))
  }

  func testRepeatingEventsAskFirst() async throws {
    let store = await make()
    let event = await add("Standup", store, details: EventDetails(repeats: .day))
    XCTAssertNil(store.move(event, to: event.start + 900, length: 60))
    XCTAssertEqual(fake.events[0].start, event.start, "Nothing happens before the answer")
    XCTAssertNotNil(store.eventQuestion)
    store.answerEventQuestion(future: false)
    XCTAssertEqual(fake.events[0].start, event.start + 900)
    XCTAssertEqual(fake.futureChanges, 0)
    XCTAssertTrue(store.canUndo)
    store.undo()
    XCTAssertEqual(fake.events[0].start, event.start)
    fake.events = []
    let series = await add("Review", store, details: EventDetails(repeats: .day))
    store.delete(series)
    store.answerEventQuestion(future: true)
    XCTAssertTrue(fake.events.isEmpty)
    XCTAssertEqual(fake.futureChanges, 1)
    XCTAssertEqual(store.undoTitle, "Undo", "A whole series does not come back")
  }

  func testUndoingANewSeriesRemovesAllOfIt() async throws {
    let store = await make()
    var draft = EventDraft(start: store.day(1) + 36000, in: store)
    draft.title = "Standup"
    draft.repeats = .week
    store.save(draft)
    XCTAssertNil(store.eventQuestion)
    // A later time may have been edited in Apple Calendar.
    store.undo()
    XCTAssertEqual(fake.events.count, 1, "Nothing happens before the answer")
    XCTAssertNotNil(store.seriesUndo)
    store.seriesUndo = nil
    XCTAssertTrue(store.canUndo)
    store.undo()
    store.confirmSeriesUndo()
    XCTAssertTrue(fake.events.isEmpty)
    XCTAssertEqual(fake.futureChanges, 1)
    XCTAssertTrue(store.canRedo)
  }

  func testUndoingARepeatRuleAsksFirst() async {
    let store = await make()
    var draft = EventDraft(await add("Rent", store))
    draft.repeats = .month
    store.save(draft)
    store.undo()
    XCTAssertEqual(fake.events[0].details?.repeats, .month)
    store.confirmSeriesUndo()
    XCTAssertNil(fake.events[0].details?.repeats)
    store.redo()
    XCTAssertEqual(fake.events[0].details?.repeats, .month)
    XCTAssertNil(store.seriesUndo)
  }

  /// The rest of a series is still there, so one time of it must not become a second series.
  func testOneTimeOfASeriesNeverStartsAnother() async throws {
    let store = await make()
    let event = await add("Standup", store, details: EventDetails(repeats: .week))
    store.delete(event)
    store.answerEventQuestion(future: false)
    store.undo()
    XCTAssertEqual(fake.events.map(\.title), ["Standup"])
    XCTAssertNil(fake.events[0].details?.repeats)
    store.redo()
    XCTAssertTrue(fake.events.isEmpty)

    let other = await add("Review", store, details: EventDetails(repeats: .week))
    store.move(other, to: other.start + 900, length: 60)
    store.answerEventQuestion(future: false)
    store.undo()
    XCTAssertEqual(fake.events[0].start, other.start)
    XCTAssertNil(fake.events[0].details?.repeats)
    store.redo()
    XCTAssertEqual(fake.events[0].start, other.start + 900)
    XCTAssertNil(fake.events[0].details?.repeats)
    XCTAssertEqual(fake.futureChanges, 0)
  }

  func testUndoKeepsWhatChangedInAppleCalendar() async throws {
    let store = await make()
    let event = await add("Gym", store)
    fake.events[0].details = EventDetails(notes: "Bring a towel")
    var draft = EventDraft(event)
    draft.title = "Yoga"
    store.save(draft)
    store.undo()
    XCTAssertEqual(fake.events[0].title, "Gym")
    XCTAssertEqual(fake.events[0].details?.notes, "Bring a towel")
    fake.events[0].details?.notes = "Bring two"
    store.redo()
    XCTAssertEqual(fake.events[0].title, "Yoga")
    XCTAssertEqual(fake.events[0].details?.notes, "Bring two")
    store.undo()
    XCTAssertEqual(fake.events[0].details?.notes, "Bring two")
  }

  func testNewerChangesInAppleCalendarWin() async throws {
    let store = await make()
    let event = await add("Gym", store)
    var draft = EventDraft(event)
    draft.title = "Yoga"
    store.save(draft)
    fake.events[0].title = "Swimming"
    store.undo()
    XCTAssertEqual(fake.events[0].title, "Swimming")
    XCTAssertFalse(store.canUndo)
    XCTAssertFalse(store.canRedo)
    // A move with an outdated copy keeps the new length.
    await store.refreshConnection()
    let now = store.data.events[0]
    fake.events[0].duration = 90
    let moved = try XCTUnwrap(store.move(now, to: now.start + 900, length: 60))
    XCTAssertEqual(moved.duration, 90)
    store.undo()
    XCTAssertEqual(fake.events[0].start, now.start)
    XCTAssertEqual(fake.events[0].duration, 90)
    // It lasts all day by now, so a time of day would be wrong.
    fake.events[0].allDay = true
    store.move(now, to: now.start + 900, length: 60)
    XCTAssertEqual(fake.events[0].start, now.start)

    fake.events = []
    draft = EventDraft(start: now.start, in: store)
    draft.title = "New"
    store.save(draft)
    fake.events[0].details = EventDetails(notes: "Important")
    store.undo()
    XCTAssertEqual(fake.events.count, 1, "Undo does not delete what was added since")
  }

  func testAnAllDaySwitchNeverDropsANewerTime() async throws {
    let store = await make()
    let zone = EventDetails(timeZone: "America/New_York")
    let event = await add("Trip", store, details: zone)
    var draft = EventDraft(event)
    draft.setAllDay(true, in: store)
    store.save(draft)
    XCTAssertTrue(fake.events[0].allDay)
    XCTAssertNil(fake.events[0].details?.timeZone)
    store.undo()
    XCTAssertEqual(fake.events[0].duration, 60)
    XCTAssertEqual(fake.events[0].details, zone)
    store.redo()
    fake.events[0].duration += 2880
    store.undo()
    XCTAssertTrue(fake.events[0].allDay)
    XCTAssertEqual(fake.events[0].duration, 1439 + 2880)
    XCTAssertFalse(store.canUndo)
  }

  func testAnOutdatedEditorNeverReplacesANewRule() async {
    let store = await make()
    let event = await add("Rent", store)
    var draft = EventDraft(event)
    draft.repeats = .week
    fake.events[0].details = EventDetails(repeats: .custom)
    store.save(draft)
    XCTAssertEqual(fake.events[0].details?.repeats, .custom)
    XCTAssertEqual(store.errorMessage, CalendarFailure.changed.localizedDescription)
    XCTAssertFalse(store.canUndo)
  }

  func testADeletedEventComesBackWithItsDetails() async {
    let store = await make()
    let details = EventDetails(
      availability: .tentative, timeZone: "America/New_York", alerts: [10], lateAlerts: [5])
    let event = await add("Call", store, details: details)
    store.delete(event)
    store.undo()
    XCTAssertEqual(fake.events.map(\.details), [details])
  }

  func testARestoredTimeIsNotItsSeries() async throws {
    let store = await make()
    var draft = EventDraft(start: store.day(1) + 36000, in: store)
    draft.title = "Standup"
    draft.repeats = .week
    let series = try XCTUnwrap(store.save(draft))
    var second = series
    second.start = store.day(8) + 36000
    fake.events.append(second)
    store.delete(series)
    store.answerEventQuestion(future: false)
    store.undo()
    XCTAssertEqual(fake.events.count, 2)
    let created = try XCTUnwrap(store.history.undo.last?.event?.after)
    XCTAssertEqual(created.externalID, series.externalID)
    XCTAssertEqual(created.details?.repeats, .week)
  }

  func testUndoWaitsWhileTheCalendarIsOff() async {
    let store = await make()
    let event = await add("Gym", store)
    store.delete(event)
    store.setSynced(fake.sources[2], false)
    store.undo()
    XCTAssertTrue(fake.events.isEmpty)
    store.setSynced(fake.sources[2], true)
    store.undo()
    XCTAssertEqual(fake.events.count, 1)
  }

  func testOnlyWhatWasEditedCounts() async {
    let store = await make()
    let event = await add(" Gym ", store, details: EventDetails(alerts: [10, 60]))
    var draft = EventDraft(event)
    XCTAssertEqual(draft.applied(store.calendar), event)
    draft.alert = 30
    XCTAssertEqual(draft.applied(store.calendar).details?.alerts, [30, 60])
    draft.alert = nil
    XCTAssertEqual(draft.applied(store.calendar).details?.alerts, [60])
  }

  func testAllDayEventsKeepTheirDaysWhenTheClocksChange() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
    func day(_ month: Int, _ day: Int) -> Date {
      calendar.date(from: DateComponents(year: 2027, month: month, day: day))!
    }
    for (length, days) in [(1439, 1), (2879, 2)] {
      var draft = EventDraft(
        Appointment(title: "Trip", start: day(3, 1), duration: length, allDay: true))
      for start in [day(3, 28), day(3, 27), day(10, 31), day(10, 30)] {
        draft.start = start
        let event = draft.applied(calendar)
        XCTAssertEqual(
          event.end + 60, calendar.date(byAdding: .day, value: days, to: start), "\(start)")
        XCTAssertEqual(EventDraft(event).days, days)
      }
    }
  }

  func testUndoCanBeTriedAgain() async {
    let store = await make()
    let event = await add("Gym", store)
    store.delete(event)
    fake.failure = CocoaError(.fileWriteUnknown)
    store.undo()
    XCTAssertTrue(store.canUndo)
    fake.failure = nil
    store.undo()
    XCTAssertEqual(fake.events.count, 1)
    // The event is gone for good, so it must not block the steps before.
    fake.events = []
    store.redo()
    XCTAssertFalse(store.canRedo)
  }

  func testFailedChangesAreReported() async {
    let store = await make()
    let event = await add("Gym", store)
    fake.events[0].start += 3600
    store.move(event, to: event.start + 900, length: 60)
    XCTAssertEqual(store.errorMessage, CalendarFailure.changed.localizedDescription)
    XCTAssertFalse(store.canUndo)
    fake.failure = CalendarFailure.missing
    store.delete(event)
    XCTAssertEqual(fake.events.count, 1)
    XCTAssertEqual(store.data.events.count, 1)
  }

  func testAFailedSaveKeepsTheDraft() async throws {
    let store = await make()
    let editor = TaskEditor()
    var draft = EventDraft(start: store.day(1) + 36000, in: store)
    draft.title = "Dentist"
    draft.notes = "Bring the letter"
    fake.failure = CocoaError(.fileWriteUnknown)
    editor.open(draft, at: .slot(store.day(1)), in: store)
    editor.close(in: store)
    XCTAssertFalse(editor.isOpen)
    XCTAssertEqual(store.unsavedEvents.map(\.draft), [draft])
    XCTAssertEqual(store.unsavedEvents.first?.title, "Dentist")
    XCTAssertNotNil(store.errorMessage)
    editor.reopen(store.unsavedEvents[0], in: store)
    XCTAssertEqual(editor.event, draft)
    XCTAssertEqual(editor.anchor, .slot(store.day(1)))
    XCTAssertTrue(store.unsavedEvents.isEmpty)
    XCTAssertNil(store.errorMessage)
    // Still not possible, and it can always be dropped.
    editor.close(in: store)
    XCTAssertEqual(store.unsavedEvents.count, 1)
    editor.reopen(store.unsavedEvents[0], in: store)
    editor.close(in: store, save: false)
    XCTAssertTrue(store.unsavedEvents.isEmpty)
    editor.open(draft, at: .slot(store.day(1)), in: store)
    editor.close(in: store)
    fake.failure = nil
    editor.reopen(store.unsavedEvents[0], in: store)
    editor.close(in: store)
    XCTAssertEqual(fake.events.map(\.details?.notes), ["Bring the letter"])
    XCTAssertTrue(store.unsavedEvents.isEmpty)
    // Dragging has nothing typed to lose.
    fake.failure = CocoaError(.fileWriteUnknown)
    store.move(store.data.events[0], to: store.day(2) + 36000, length: 60)
    XCTAssertTrue(store.unsavedEvents.isEmpty)
  }

  func testAFailedAnswerKeepsTheDraft() async throws {
    let store = await make()
    let event = await add("Standup", store, details: EventDetails(repeats: .day))
    var draft = EventDraft(event)
    draft.title = "Review"
    store.save(draft)
    XCTAssertNotNil(store.eventQuestion)
    XCTAssertTrue(store.unsavedEvents.isEmpty, "Waiting for an answer is no failure")
    store.eventQuestion = nil
    store.save(draft)
    fake.failure = CocoaError(.fileWriteUnknown)
    store.answerEventQuestion(future: false)
    XCTAssertEqual(store.unsavedEvents.map(\.draft), [draft])
    // Deleting asks as well, but does not bring back an older draft.
    store.dropUnsaved(store.unsavedEvents[0].id)
    store.delete(event)
    store.answerEventQuestion(future: false)
    XCTAssertTrue(store.unsavedEvents.isEmpty)
  }

  func testAnUnsavedEditFollowsItsEvent() async throws {
    let store = await make()
    let event = await add("Gym", store)
    let editor = TaskEditor()
    var draft = EventDraft(event)
    draft.title = "Yoga"
    // Moved elsewhere in the meantime.
    fake.events[0].start += 3600
    fake.events[0].details = EventDetails(notes: "Bring a towel")
    store.save(draft)
    XCTAssertEqual(store.unsavedEvents.count, 1)
    await store.refreshConnection()
    editor.reopen(store.unsavedEvents[0], in: store)
    XCTAssertEqual(editor.event?.title, "Yoga")
    XCTAssertEqual(editor.event?.start, event.start + 3600)
    XCTAssertEqual(editor.event?.notes, "Bring a towel")
    XCTAssertEqual(editor.anchor, .block(store.data.events[0].id, store.day(1)))
    editor.close(in: store)
    XCTAssertEqual(fake.events.map(\.title), ["Yoga"])
    // It is not gone while its calendar is off.
    draft = EventDraft(store.data.events[0])
    draft.title = "Climbing"
    store.setSynced(fake.sources[2], false)
    store.save(draft)
    XCTAssertEqual(store.unsavedEvents[0].draft.renewed(in: store), draft)
    store.dropUnsaved(store.unsavedEvents[0].id)
    store.setSynced(fake.sources[2], true)
    await store.refreshConnection()
    // Deleted elsewhere, so it can only become a new one.
    draft = EventDraft(store.data.events[0])
    draft.notes = "Bring two"
    fake.events = []
    store.save(draft)
    await store.refreshConnection()
    editor.reopen(store.unsavedEvents[0], in: store)
    XCTAssertNil(editor.event?.original)
    XCTAssertEqual(editor.anchor, .slot(store.day(1)))
    editor.close(in: store)
    XCTAssertEqual(fake.events.map(\.title), ["Yoga"])
    XCTAssertEqual(fake.events[0].details?.notes, "Bring two")
  }

  func testTasksTurnIntoEventsAndBack() async throws {
    let store = await make()
    let editor = TaskEditor()
    var draft = TaskDraft(start: store.day(1) + 36000)
    draft.title = "Call"
    draft.length = 45
    draft.scheduled = true
    draft.tags = ["phone"]
    editor.open(draft, at: .slot(store.day(1)), in: store)
    editor.makeEvent(in: store)
    XCTAssertNil(editor.draft)
    XCTAssertEqual(editor.event?.title, "Call")
    editor.event?.notes = "Ask about the date"
    editor.makeTask()
    XCTAssertEqual(editor.draft?.length, 45)
    XCTAssertEqual(editor.draft?.notes, "Ask about the date")
    XCTAssertEqual(editor.draft?.tags, ["phone"])
    editor.draft?.estimate = "90"
    editor.makeEvent(in: store)
    editor.makeTask()
    XCTAssertEqual(editor.draft?.estimate, "90")
    editor.makeEvent(in: store)
    editor.escape(in: store)
    XCTAssertEqual(fake.events.map(\.title), ["Call"])
    XCTAssertEqual(fake.events[0].duration, 45)
    XCTAssertEqual(fake.events[0].details?.notes, "Ask about the date")
    XCTAssertTrue(store.data.tasks.isEmpty)
    let event = store.data.events[0]
    XCTAssertEqual(editor.selected, event.id)
    var edit = EventDraft(event)
    editor.open(edit, at: .block(event.id, store.day(1)), in: store)
    edit.title = "Talk"
    editor.event = edit
    editor.escape(in: store)
    XCTAssertEqual(fake.events[0].title, "Call", "Escape drops an edit")
  }

  func testAnEventKeepsItsDetailsWhileItIsSomethingElse() async throws {
    let store = await make()
    store.data.projects = [Project(name: "P", color: .blue)]
    let editor = TaskEditor()
    var draft = TaskDraft(start: store.day(1) + 36000)
    draft.title = "Call"
    draft.scheduled = true
    editor.open(draft, at: .slot(store.day(1)), in: store)
    editor.makeEvent(in: store)
    XCTAssertEqual(editor.event?.length, 30)
    editor.event?.calendarID = "work"
    editor.event?.location = "Main Street 1"
    editor.event?.repeats = .week
    editor.event?.alert = 15
    editor.event?.setAllDay(true, in: store)
    editor.event?.setEnd(store.day(2), calendar: store.calendar)
    var expected = try XCTUnwrap(editor.event)
    for asProject in [false, true] {
      if asProject { editor.makeProject(in: store) } else { editor.makeTask() }
      XCTAssertNotNil(editor.draft)
      // Dragging it on the calendar closes the editor and opens it again.
      let (task, event) = (try XCTUnwrap(editor.draft), editor.switchedEvent)
      editor.close(in: store, save: false)
      XCTAssertNil(editor.switchedEvent)
      editor.open(task, at: .slot(store.day(1)), in: store, switchedFrom: event)
      editor.draft?.title += "!"
      editor.draft?.notes = "Ask about the date"
      editor.draft?.start += 86400
      editor.draft?.length = 45
      (expected.title, expected.notes) = (expected.title + "!", "Ask about the date")
      (expected.start, expected.length) = (expected.start + 86400, 45)
      editor.makeEvent(in: store)
      XCTAssertEqual(editor.event, expected)
    }
    // The next entry starts from scratch.
    editor.close(in: store, save: false)
    editor.open(draft, at: .slot(store.day(1)), in: store)
    editor.makeEvent(in: store)
    XCTAssertEqual(editor.event?.location, "")
    XCTAssertEqual(editor.event?.calendarID, "home")
  }

  func testTasksTurnIntoTimeForAProjectAndBack() async throws {
    let store = await make()
    let groups = ["One", "Two"].map { TaskGroup(name: $0) }
    let project = Project(name: "P", color: .blue, groups: groups)
    store.data.projects = [project, Project(name: "Q", color: .orange)]
    let editor = TaskEditor()
    func open(_ place: TaskEditor.Anchor = .slot(.now)) {
      var draft = TaskDraft(start: store.day(1) + 36000)
      draft.title = "Call"
      draft.scheduled = place != .button
      draft.length = 90
      editor.open(draft, at: place, in: store)
    }
    open()
    editor.makeProject(in: store)
    XCTAssertEqual(editor.kind, .project)
    editor.escape(in: store)
    XCTAssertTrue(store.data.blocks.isEmpty, "Nothing to set time aside for")
    XCTAssertTrue(store.data.tasks.isEmpty)
    XCTAssertNil(editor.selected)

    open()
    editor.makeProject(in: store)
    editor.draft?.projectID = project.id
    editor.makeEvent(in: store)
    editor.makeProject(in: store)
    XCTAssertNotNil(editor.draft)
    XCTAssertNil(editor.draft?.groupID, "Still the whole project")
    editor.makeEvent(in: store)
    XCTAssertEqual(editor.kind, .event)
    XCTAssertEqual(editor.event?.title, "Call")
    editor.makeTask()
    XCTAssertEqual(editor.kind, .task)
    XCTAssertEqual(editor.draft?.title, "Call")
    editor.close(in: store)
    XCTAssertEqual(store.data.tasks.map(\.groupID), [groups[0].id], "A task needs a group")
    XCTAssertTrue(store.data.blocks.isEmpty)
    store.undo()
    open()
    editor.draft?.projectID = project.id
    editor.draft?.groupID = groups[1].id
    editor.makeEvent(in: store)
    editor.makeProject(in: store)
    editor.close(in: store)
    let block = try XCTUnwrap(store.data.blocks.first)
    XCTAssertEqual(block.groupID, groups[1].id)
    XCTAssertEqual(block.start, store.day(1) + 36000)
    XCTAssertEqual(block.duration, 90)
    XCTAssertEqual(editor.selected, block.id)
    XCTAssertTrue(store.data.tasks.isEmpty)
    XCTAssertTrue(fake.events.isEmpty)
    store.undo()
    XCTAssertTrue(store.data.blocks.isEmpty)

    // Its group is gone by the time it is saved.
    open()
    editor.draft?.projectID = project.id
    editor.draft?.groupID = UUID()
    editor.makeProject(in: store)
    editor.close(in: store)
    XCTAssertTrue(store.data.blocks.isEmpty)
    XCTAssertTrue(store.data.tasks.isEmpty)

    // From the button, without a time yet.
    store.data.projects.removeLast()
    open(.button)
    editor.makeProject(in: store)
    editor.close(in: store)
    XCTAssertEqual(store.data.blocks.map(\.projectID), [project.id])
    XCTAssertEqual(store.data.blocks.map(\.duration), [TimeBlock.defaultLength])
    XCTAssertNotEqual(store.data.blocks[0].start, store.day(1) + 36000, "Looks for a free hour")
  }

  func testVideoLinksAreFound() {
    func call(_ details: EventDetails) -> String? {
      Appointment(title: "", start: .now, duration: 30, details: details).call?.absoluteString
    }
    XCTAssertEqual(
      call(EventDetails(notes: "See https://example.com or https://us02web.zoom.us/j/1?pwd=a")),
      "https://us02web.zoom.us/j/1?pwd=a")
    XCTAssertEqual(
      call(EventDetails(location: "meet.google.com/abc-defg-hij"))?.hasSuffix(
        "meet.google.com/abc-defg-hij"), true)
    XCTAssertNil(call(EventDetails(location: "Main Street 1", notes: "https://notzoom.us")))
  }
}
