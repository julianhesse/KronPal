import XCTest

@testable import KronPal_iPhone

/// Delivers to the other device when a test says so.
@MainActor private final class FakeChannel: ParcelChannel {
  var isConnected = true
  var isReachable = true
  var posted: [(kind: Parcel.Kind, data: Data)] = []
  /// Everything handed over in the background, also what was replaced.
  var count = 0
  var partner: PlanSync?
  func message(_ data: Data, answer: @escaping (Data?) -> Void) {
    guard let partner else { return answer(nil) }
    answer(partner.receive(data) ?? Data())
  }
  func post(_ data: Data, as kind: Parcel.Kind) {
    if kind != .received { posted.removeAll { $0.kind == kind } }
    posted.append((kind, data))
    count += 1
  }
  func isWaiting(_ kind: Parcel.Kind) -> Bool { posted.contains { $0.kind == kind } }
}

@MainActor final class PlanSyncTests: XCTestCase {
  private final class Side {
    let store: Store
    let channel = FakeChannel()
    let reminders = FakeCalendarService()
    let sync: PlanSync
    init(_ clock: AppClock, isPhone: Bool) {
      let disk = FileManager.default
      let target = URL.temporaryDirectory.appending(path: UUID().uuidString)
      folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
      try? disk.createDirectory(at: target, withIntermediateDirectories: true)
      try? disk.createSymbolicLink(at: folder, withDestinationURL: target)
      real = target
      store = Store(
        clock: clock, file: folder.appending(path: "kronpal.sqlite"), service: reminders)
      sync = PlanSync(store, channel, writesReminders: isPhone) {}
      sync.clock = clock.read
    }
    /// A link, so that the file can go away without SQLite noticing. Then nothing can be saved.
    private let folder: URL
    private let real: URL
    func setSaving(_ works: Bool) throws {
      if works {
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: real)
      } else {
        try FileManager.default.removeItem(at: folder)
      }
    }
    var titles: [String] { store.data.tasks.map(\.title).sorted() }
    var waiting: Int { (try? store.database?.outgoing().count) ?? 0 }
  }
  private var instant = Date(timeIntervalSince1970: 1_797_930_000)
  private func side(isPhone: Bool) -> Side {
    Side(AppClock { self.instant }, isPhone: isPhone)
  }
  private func connect(_ a: Side, _ b: Side) {
    a.channel.partner = b.sync
    b.channel.partner = a.sync
  }
  /// Hands over what is waiting in the background, and the answers.
  private func deliver(_ from: Side, _ to: Side) {
    let parcels = from.channel.posted
    from.channel.posted = []
    for (_, data) in parcels {
      if let answer = to.sync.receive(data) { to.channel.post(answer, as: .received) }
    }
  }
  private func exchange(_ a: Side, _ b: Side) {
    for _ in 0..<3 {
      a.sync.send()
      b.sync.send()
      deliver(a, b)
      deliver(b, a)
    }
  }

  func testBothGetEverythingAndThenOnlyChanges() {
    let (phone, watch) = (side(isPhone: true), side(isPhone: false))
    connect(phone, watch)
    phone.store.addTask("One")
    watch.store.addTask("Two")
    exchange(phone, watch)
    XCTAssertEqual(phone.titles, ["One", "Two"])
    XCTAssertEqual(watch.titles, ["One", "Two"])
    XCTAssertEqual([phone.waiting, watch.waiting], [0, 0])
    XCTAssertEqual(phone.channel.count, 0, "Both are open, so nothing has to wait")
    for side in [phone, watch] { side.channel.isReachable = false }
    watch.store.addTask("Three")
    exchange(phone, watch)
    XCTAssertEqual(phone.titles, ["One", "Three", "Two"])
    XCTAssertEqual(watch.waiting, 0)
  }
  func testWhatWasNotSavedIsNotConfirmed() throws {
    let (phone, watch) = (side(isPhone: true), side(isPhone: false))
    connect(phone, watch)
    exchange(phone, watch)
    watch.store.addTask("Important")
    let waiting = watch.waiting
    XCTAssertGreaterThan(waiting, 0)
    try phone.setSaving(false)
    phone.store.addTask("Unsaved")
    for isReachable in [true, false] {
      watch.channel.isReachable = isReachable
      watch.sync.send()
      deliver(watch, phone)
      deliver(phone, watch)
      XCTAssertEqual(watch.waiting, waiting)
    }
    XCTAssertNil(watch.sync.receive(Data("nonsense".utf8)))
    XCTAssertNotNil(phone.store.storageError)
    try phone.setSaving(true)
    instant += 3600
    exchange(phone, watch)
    XCTAssertNil(phone.store.storageError)
    XCTAssertNil(phone.store.errorMessage)
    XCTAssertEqual(watch.waiting, 0)
    XCTAssertEqual(phone.titles, ["Important", "Unsaved"])
  }
  func testLostParcelsAndAnswersAreSentAgain() {
    let (phone, watch) = (side(isPhone: true), side(isPhone: false))
    for side in [phone, watch] { side.channel.isReachable = false }
    watch.store.addTask("One")
    watch.sync.send()
    watch.sync.send()
    XCTAssertEqual(watch.channel.count, 1)
    // The system says it was delivered, but it never arrived.
    watch.channel.posted = []
    watch.sync.send()
    XCTAssertEqual(watch.channel.count, 1)
    instant += 31
    watch.sync.send()
    XCTAssertEqual(watch.channel.count, 2)
    // It arrives, but the answer does not.
    deliver(watch, phone)
    phone.channel.posted = []
    instant += 121
    exchange(watch, phone)
    XCTAssertEqual(watch.waiting, 0)
    XCTAssertEqual(phone.titles, ["One"])
  }
  func testAnotherWatchAndBackAgain() throws {
    let (phone, first) = (side(isPhone: true), side(isPhone: false))
    let second = side(isPhone: false)
    phone.store.addTask("One")
    connect(phone, first)
    exchange(phone, first)
    connect(phone, second)
    phone.sync.heard(from: try XCTUnwrap(second.store.database?.device))
    exchange(phone, second)
    phone.store.addTask("Two")
    exchange(phone, second)
    XCTAssertEqual(second.titles, ["One", "Two"])
    XCTAssertEqual(first.titles, ["One"])
    connect(phone, first)
    phone.sync.heard(from: try XCTUnwrap(first.store.database?.device))
    exchange(phone, first)
    XCTAssertEqual(first.titles, ["One", "Two"])
  }
  func testReminderCompletedOnTheWatchReachesAppleReminders() async {
    let (phone, watch) = (side(isPhone: true), side(isPhone: false))
    connect(phone, watch)
    var reminder = WorkItem(title: "Milk", estimate: 30, touched: instant)
    reminder.reminderID = "milk"
    phone.reminders.reminders = [reminder]
    await phone.store.connect(.reminders)
    let id = WorkItem.id(reminder: "milk")
    phone.store.update(id) { $0.start = self.instant }
    exchange(phone, watch)
    guard let task = watch.store.task(id) else { return XCTFail("Planned ones are on the watch") }
    watch.store.toggleDone(task)
    exchange(phone, watch)
    XCTAssertEqual(phone.reminders.completions["milk"], true)
    XCTAssertEqual(watch.reminders.completions, [:])
  }
  func testOlderCalendarDoesNotReplaceNewerOne() throws {
    let watch = side(isPhone: false)
    func calendar(_ title: String) throws -> Data {
      var event = Appointment(title: title, start: instant, duration: 30)
      event.externalID = "1"
      return try Parcel.encode(LinkedCalendar(events: [event]))
    }
    watch.sync.receive(try calendar("New"), made: instant)
    watch.sync.receive(try calendar("Old"), made: instant - 60)
    XCTAssertEqual(watch.store.data.events.map(\.title), ["New"])
  }
  /// The phone wakes up long after the timer was paused on the watch, and had to guess.
  func testPauseOnTheWatchWinsOverTheGuessOfThePhone() throws {
    for phoneSendsFirst in [false, true] {
      let (phone, watch) = (side(isPhone: true), side(isPhone: false))
      let task = phone.store.addTask("Write", estimate: 60)
      phone.store.start(task)
      connect(phone, watch)
      exchange(phone, watch)
      for side in [phone, watch] { side.channel.isReachable = false }
      instant += 600
      watch.store.pause()
      instant += 4200
      if phoneSendsFirst {
        phone.store.tick()
        XCTAssertNotNil(phone.store.awaySince)
        phone.sync.send()
        deliver(phone, watch)
      }
      exchange(watch, phone)
      exchange(watch, phone)
      for store in [phone.store, watch.store] {
        XCTAssertNil(store.awaySince)
        XCTAssertFalse(store.running)
        XCTAssertEqual(store.current?.id, task.id)
        XCTAssertEqual(store.invested(task.id), 600, accuracy: 0.1)
        XCTAssertEqual(store.elapsed, 600, accuracy: 0.1)
      }
    }
  }
  func testAddingTimeOnTheWatchIsNoReasonToStop() {
    let (phone, watch) = (side(isPhone: true), side(isPhone: false))
    let task = phone.store.addTask("Write", estimate: 60)
    phone.store.start(task)
    instant += 300
    phone.store.pause()
    instant += 300
    phone.store.resume()
    connect(phone, watch)
    exchange(phone, watch)
    for side in [phone, watch] { side.channel.isReachable = false }
    instant += 600
    watch.store.adjust(30)
    instant += 4200
    exchange(watch, phone)
    exchange(watch, phone)
    for store in [phone.store, watch.store] {
      XCTAssertTrue(store.running)
      XCTAssertEqual(store.elapsed, 5100, accuracy: 0.1)
      XCTAssertEqual(store.remaining, 300, accuracy: 0.1)
    }
  }
  /// Paused and resumed on the watch while the phone slept. The last change is later than its guess.
  func testBreakBeforeResumingOnTheWatchDoesNotCount() {
    for phoneSendsFirst in [false, true] {
      // Once with midnight in the stretch the phone has to guess about.
      for begin in [instant, Calendar.current.startOfDay(for: instant + 86400) - 1200] {
        instant = begin
        let (phone, watch) = (side(isPhone: true), side(isPhone: false))
        let task = phone.store.addTask("Write", estimate: 60)
        phone.store.start(task)
        connect(phone, watch)
        exchange(phone, watch)
        for side in [phone, watch] { side.channel.isReachable = false }
        instant += 600
        watch.store.pause()
        instant += 3600
        watch.store.resume()
        instant += 600
        if phoneSendsFirst {
          phone.store.tick()
          phone.sync.send()
          deliver(phone, watch)
        }
        exchange(watch, phone)
        exchange(watch, phone)
        for store in [phone.store, watch.store] {
          XCTAssertTrue(store.running)
          XCTAssertEqual(store.elapsed, 1200, accuracy: 0.1)
          XCTAssertEqual(store.invested(task.id), 1200, accuracy: 0.1)
        }
      }
    }
  }
  func testCorrectedTimeIsNotShortened() throws {
    let (phone, watch) = (side(isPhone: true), side(isPhone: false))
    let task = phone.store.addTask("Write", estimate: 60)
    phone.store.start(task)
    connect(phone, watch)
    exchange(phone, watch)
    for side in [phone, watch] { side.channel.isReachable = false }
    instant += 600
    watch.store.pause()
    let i = try XCTUnwrap(watch.store.data.log.indices.first)
    (watch.store.data.log[i].seconds, watch.store.data.log[i].edited) = (1800, true)
    instant += 4200
    phone.store.tick()
    phone.sync.send()
    deliver(phone, watch)
    exchange(watch, phone)
    exchange(watch, phone)
    for store in [phone.store, watch.store] {
      XCTAssertEqual(store.invested(task.id), 1800, accuracy: 0.1)
    }
  }
  func testLateAnswerDoesNotCountForAnotherWatch() throws {
    let (phone, first) = (side(isPhone: true), side(isPhone: false))
    let second = side(isPhone: false)
    for side in [phone, first, second] { side.channel.isReachable = false }
    phone.store.addTask("One")
    phone.sync.heard(from: try XCTUnwrap(first.store.database?.device))
    phone.sync.send()
    let late = try XCTUnwrap(first.sync.receive(phone.channel.posted[0].data))
    phone.sync.heard(from: try XCTUnwrap(second.store.database?.device))
    phone.sync.receive(late)
    exchange(phone, second)
    XCTAssertEqual(second.titles, ["One"])
    XCTAssertEqual(phone.waiting, 0)
  }
  func testLargeCalendarIsSentUntilConfirmed() throws {
    let (phone, watch) = (side(isPhone: true), side(isPhone: false))
    for side in [phone, watch] { side.channel.isReachable = false }
    exchange(phone, watch)
    var event = Appointment(title: "Dentist", start: instant, duration: 30)
    event.externalID = "1"
    phone.sync.share(try Parcel.encode(LinkedCalendar(events: [event])), made: instant)
    phone.sync.send()
    XCTAssertEqual(phone.channel.posted.map(\.kind), [.calendar])
    phone.channel.posted = []
    instant += 31
    exchange(phone, watch)
    XCTAssertEqual(watch.store.data.events.map(\.title), ["Dentist"])
    let count = phone.channel.count
    instant += 3600
    exchange(phone, watch)
    XCTAssertEqual(phone.channel.count, count, "Confirmed, so there is nothing left to send")
  }
}
