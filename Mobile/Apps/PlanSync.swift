import Foundation

/// What the watch needs from Apple Calendar on the iPhone, where it is connected.
nonisolated struct LinkedCalendar: Codable, Equatable {
  var events: [Appointment] = []
  var sources: [SyncSource] = []
  var colors: [String: Hue] = [:]
}

extension Store {
  var linkedCalendar: LinkedCalendar {
    LinkedCalendar(
      events: data.events.filter {
        $0.externalID != nil && $0.end > day(-1) && $0.start < day(8)
      }.map {
        var event = $0
        // Notes, guests and links stay on the iPhone.
        event.details = $0.isFree ? EventDetails(isFree: true) : nil
        return event
      }, sources: data.sync.sources, colors: data.sync.colors)
  }
  func receive(_ calendar: LinkedCalendar) {
    guard calendar != linkedCalendar else { return }
    var next = data
    next.events.removeAll { $0.externalID != nil }
    next.events += calendar.events
    next.sync.sources = calendar.sources
    next.sync.colors = calendar.colors
    data = next
  }
}

/// What iPhone and Apple Watch send each other.
struct Parcel: Codable {
  enum Kind: String, Codable {
    /// Changes the other device does not have yet, or everything for one that is new.
    case records, all
    /// The answer once they are saved there.
    case received
    /// Events from the iPhone, if there are too many for the usual way.
    case calendar
  }
  var kind: Kind
  /// The device that sent it.
  var from: String
  /// Changes with every new partner, and comes back in the answer. So an answer that took long does
  /// not count for another device.
  var round = ""
  var records: [Record] = []
  /// For an answer, whether it is about everything.
  var isAll = false
  var calendar: Data?
  var made: Date?

  /// Encodes the same content the same way each time.
  static func encode<T: Encodable>(_ value: T) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return try encoder.encode(value)
  }
  /// The stamps are enough to know which version of a row arrived.
  var receipt: [Record] {
    records.map { Record(table: $0.table, id: $0.id, values: [:], stamps: $0.stamps) }
  }
}

/// How parcels get to the other device.
protocol ParcelChannel: AnyObject {
  /// Whether both apps are there at all.
  var isConnected: Bool { get }
  var isReachable: Bool { get }
  /// Sends it while both apps are running. The answer is nil if it did not get through, and empty if
  /// the other device could not save it.
  func message(_ data: Data, answer: @escaping (Data?) -> Void)
  /// Delivers it later, also while neither app is open. Takes the place of a waiting one of its kind.
  func post(_ data: Data, as kind: Parcel.Kind) throws
  func isWaiting(_ kind: Parcel.Kind) -> Bool
}

/// Keeps two devices the same. Both have the whole database and send each other the rows that changed,
/// so either works alone and catches up later. Rows stay on the list until the other device confirms
/// that it saved them. Receiving a row twice does no harm.
final class PlanSync {
  /// The device that has everything up to the changes still on the list.
  private static let partner = "link_partner"
  /// The device heard from last, which may not have everything yet, and the round for it.
  private static let peer = "link_peer"
  private static let round = "link_round"
  private static let calendarDate = "link_calendar_date"
  /// Messages can have 64 KB. Anything larger goes as a file.
  nonisolated static let messageLimit = 50_000
  /// Seconds until something unanswered is sent again.
  private static let patience: [Double] = [30, 120, 600]

  private struct Sent {
    let kind: Parcel.Kind
    let data: Data
    let receipt: [Record]
    var date: Date
  }
  private let store: Store
  private unowned let channel: any ParcelChannel
  /// Only the iPhone can change Apple Reminders.
  private let writesReminders: Bool
  /// Runs after something arrived, also in the background.
  private let received: () -> Void
  var clock: () -> Date = { Date() }
  /// On its way in the background, which can take a while.
  private var posted: Sent?
  private var tries = 0
  /// A message is on its way, which takes a moment.
  private var messaging = false
  private var scheduled: Task<Void, Never>?
  private var retry: Task<Void, Never>?

  init(
    _ store: Store, _ channel: any ParcelChannel, writesReminders: Bool,
    received: @escaping () -> Void
  ) {
    self.store = store
    self.channel = channel
    self.writesReminders = writesReminders
    self.received = received
  }
  private func setting(_ key: String) -> String? { try? store.database?.deviceSetting(key) }
  private var partner: String? { setting(Self.partner) }
  /// A calendar that was too large for the usual way. Only the latest one counts.
  private var calendar: (content: Data, made: Date, sent: Date?, tries: Int)?

  // MARK: Sending

  /// Sends soon. Several changes in a row go together.
  func changed() {
    guard scheduled == nil else { return }
    scheduled = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(300))
      self?.scheduled = nil
      self?.send()
    }
  }
  func send() {
    guard channel.isConnected, let database = store.database else { return }
    do {
      try sendCalendar(from: database.device)
      guard !messaging else { return }
      let round = try currentRound(in: database)
      let kind: Parcel.Kind = partner == nil ? .all : .records
      let records = try database.outgoing(all: kind == .all)
      guard kind == .all || !records.isEmpty else { return }
      let parcel = Parcel(kind: kind, from: database.device, round: round, records: records)
      let sent = Sent(
        kind: kind, data: try Parcel.encode(parcel), receipt: parcel.receipt, date: clock())
      if channel.isReachable, sent.data.count < Self.messageLimit { message(sent) } else { try post(sent) }
    } catch { store.errorMessage = error.localizedDescription }
  }
  private func currentRound(in database: Database) throws -> String {
    if let round = setting(Self.round) { return round }
    let round = UUID().uuidString
    try database.setDeviceSetting(Self.round, round)
    return round
  }
  /// Events for the watch, sent until it confirms them. Nil when they go the usual way again.
  func share(_ content: Data?, made: Date) {
    guard let content else { return calendar = nil }
    guard calendar?.content != content else { return }
    calendar = (content, made, nil, 0)
    changed()
  }
  /// Confirmed ones stay, so that the same is not sent twice.
  private var confirmedCalendar: Date?
  private func sendCalendar(from device: String) throws {
    guard let waiting = calendar, confirmedCalendar != waiting.made else { return }
    if let sent = waiting.sent {
      let delay = Self.patience[min(waiting.tries, Self.patience.count - 1)]
      guard clock().timeIntervalSince(sent) >= delay, !channel.isWaiting(.calendar) else {
        return tryAgainLater()
      }
      calendar?.tries += 1
    }
    let parcel = Parcel(
      kind: .calendar, from: device, calendar: waiting.content, made: waiting.made)
    try channel.post(Parcel.encode(parcel), as: .calendar)
    calendar?.sent = clock()
    tryAgainLater()
  }
  private func message(_ sent: Sent) {
    messaging = true
    channel.message(sent.data) { [weak self] answer in
      guard let self else { return }
      messaging = false
      guard let answer else {
        do { try post(sent) } catch { store.errorMessage = error.localizedDescription }
        return
      }
      if answer.isEmpty { return tryAgainLater() }
      receive(answer)
      // Also when it came too late to count, as nothing else was sent meanwhile.
      changed()
    }
  }
  private func post(_ sent: Sent) throws {
    if let posted {
      let isDue = clock().timeIntervalSince(posted.date) >= delay && !channel.isWaiting(posted.kind)
      // Everything is a lot, so later changes wait until it arrived. Other changes go together with
      // those that are still waiting.
      let isCovered = posted.data == sent.data || posted.kind == .all && sent.kind == .all
      if isCovered, !isDue { return tryAgainLater() }
      tries = isCovered ? tries + 1 : 0
    }
    try channel.post(sent.data, as: sent.kind)
    posted = sent
    tryAgainLater()
  }
  private var delay: Double { Self.patience[min(tries, Self.patience.count - 1)] }
  /// Transfers and answers can get lost. Coming back to the app tries again as well.
  private func tryAgainLater() {
    guard retry == nil else { return }
    retry = Task { [weak self, delay] in
      try? await Task.sleep(for: .seconds(delay))
      guard !Task.isCancelled else { return }
      self?.retry = nil
      self?.send()
    }
  }

  // MARK: Receiving

  /// Another device than before, such as after switching to another watch. It missed what was
  /// confirmed since, so it needs everything.
  func heard(from device: String) {
    guard let database = store.database, setting(Self.peer) != device else { return }
    let isFirst = setting(Self.peer) == nil
    do {
      // First of all, so that nothing counts for the new one that was meant for the old one.
      try database.setDeviceSetting(Self.partner, nil)
      try database.setDeviceSetting(Self.calendarDate, nil)
      // What is on its way to the first one is right.
      if !isFirst { try database.setDeviceSetting(Self.round, UUID().uuidString) }
      try database.setDeviceSetting(Self.peer, device)
    } catch { return tryAgainLater() }
    if !isFirst {
      (posted, tries, confirmedCalendar) = (nil, 0, nil)
      calendar = calendar.map { ($0.content, $0.made, nil, 0) }
    }
    changed()
  }
  /// Returns the answer. Nil if there is none, as it was not saved or is an answer itself.
  @discardableResult func receive(_ data: Data) -> Data? {
    guard let parcel = try? JSONDecoder().decode(Parcel.self, from: data) else { return nil }
    // An old answer says nothing about who is there now.
    if parcel.kind != .received { heard(from: parcel.from) }
    switch parcel.kind {
    case .received:
      confirm(parcel)
      return nil
    case .calendar:
      guard let calendar = parcel.calendar, let made = parcel.made,
        receive(calendar, made: made), let device = store.database?.device
      else { return nil }
      return try? Parcel.encode(Parcel(kind: .received, from: device, made: made))
    case .records, .all:
      let before = reminders
      guard store.receive(parcel.records), let database = store.database else { return nil }
      if writesReminders {
        for (id, done) in reminders where before[id] != nil && before[id] != done {
          if let task = store.task(id) { store.syncCompletion(task) }
        }
      }
      received()
      return try? Parcel.encode(
        Parcel(
          kind: .received, from: database.device, round: parcel.round, records: parcel.receipt,
          isAll: parcel.kind == .all))
    }
  }
  private var reminders: [UUID: Bool] {
    guard writesReminders else { return [:] }
    return Dictionary(
      firstWins: store.data.tasks.filter { $0.reminderID != nil }.map { ($0.id, $0.done) })
  }
  /// The other device has saved these.
  private func confirm(_ parcel: Parcel) {
    if let made = parcel.made {
      if let waiting = calendar, abs(waiting.made.timeIntervalSince(made)) < 0.01 {
        confirmedCalendar = waiting.made
      }
      return
    }
    guard let database = store.database, parcel.round == setting(Self.round) else { return }
    guard setting(Self.peer) ?? parcel.from == parcel.from else {
      // Another device than the one this was for. It starts from the beginning.
      return heard(from: parcel.from)
    }
    do {
      if setting(Self.peer) == nil { try database.setDeviceSetting(Self.peer, parcel.from) }
      try database.markSent(parcel.records)
      if parcel.isAll { try database.setDeviceSetting(Self.partner, parcel.from) }
    } catch { return tryAgainLater() }
    if posted?.receipt == parcel.records { posted = nil }
    tries = 0
    retry?.cancel()
    retry = nil
    // Something may have changed in the meantime.
    changed()
  }
  /// The same calendar can come in two ways, so an older one can arrive last.
  /// True once it, or a newer one, is saved.
  @discardableResult func receive(_ calendar: Data, made: Date) -> Bool {
    guard let database = store.database,
      let calendar = try? JSONDecoder().decode(LinkedCalendar.self, from: calendar)
    else { return false }
    if let last = setting(Self.calendarDate).flatMap(DateFormat.instant), made < last { return true }
    store.receive(calendar)
    guard store.save() else { return false }
    try? database.setDeviceSetting(Self.calendarDate, DateFormat.instant(made))
    received()
    return true
  }
}
