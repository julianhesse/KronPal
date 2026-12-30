import XCTest

@testable import KronPal

/// A KronPal with its own clock and database, which only exchanges changes when a test says so.
@MainActor final class Device {
  var date: Date
  let store: Store
  let reminders = FakeCalendarService()
  init(_ file: URL, _ date: Date) {
    self.date = date
    var read: () -> Date = { date }
    store = Store(clock: AppClock { read() }, file: file, service: reminders)
    read = { [unowned self] in self.date }
  }
  var database: Database { store.database! }
  var rows: Rows { store.data.rows(database.format) }
}

/// Goes through JSON, as a real transfer would.
@MainActor func send(_ from: Device, to others: [Device]) throws {
  let records = try from.database.outgoing()
  let data = try JSONEncoder().encode(records)
  for other in others {
    other.store.receive(try JSONDecoder().decode([Record].self, from: data))
    XCTAssertNil(other.store.storageError)
    XCTAssertNil(other.store.errorMessage)
  }
  try from.database.markSent(records)
}
@MainActor func sync(_ devices: Device...) throws {
  for _ in 0..<2 {
    for device in devices { try send(device, to: devices.filter { $0 !== device }) }
  }
}
