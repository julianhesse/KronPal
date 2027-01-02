import Foundation
import UserNotifications

/// A notification from the system. It is handed over ahead of time, so it also comes while KronPal
/// is closed.
nonisolated struct Notice: Equatable, Identifiable {
  let id: String
  let title: String
  let body: String
  let date: Date
  /// Decides which buttons it has. Nil for none.
  var category: String?
  /// The timer or event its buttons are about. It can be pressed long after that is over.
  var subject: UUID?
  /// The timer that one about an event can pause.
  var timer: UUID?
}

/// Hands notifications to the system.
protocol NoticeService: AnyObject {
  /// Forgets everything that is waiting, such as from the last launch.
  func removeAll()
  func remove(_ ids: [String])
  /// Replaces one that is waiting under the same ID.
  /// `failed` runs on the main thread when the system did not take it.
  func add(_ notice: Notice, failed: @escaping @MainActor @Sendable () -> Void)
  /// `done` runs once the system has everything from before.
  func flush(_ done: @escaping @Sendable () -> Void)
}

extension Store {
  /// The system keeps at most 64 waiting notifications.
  static let noticeLimit = 60
  /// While KronPal is open its own alarm rings and takes back the notification before it arrives.
  static let noticeDelay: Double = 5
  /// How long one that is due is left alone. The system may be about to show it.
  private static let noticeGrace: Double = 60
  /// Minutes before an event to pick from in Settings.
  static let eventLeads = [0, 5, 10, 15, 30, 60]

  /// What to notify about, the next ones first.
  var notices: [Notice] {
    guard data.notifications else { return [] }
    let all = (data.notifyTasks ? taskNotices : []) + eventNotices
      + (data.notifyDeadlines ? deadlineNotices : [])
    let sorted = all.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
    // Those that are due already have left the system, or are about to.
    let due = sorted.prefix { $0.date <= now }
    return Array(due + sorted.dropFirst(due.count).prefix(Self.noticeLimit))
  }
  /// The same tasks and time blocks the alarm rings for.
  private var taskNotices: [Notice] {
    // The alarm takes over at the start. When it cannot, the notification has to get through.
    let cutoff = data.alarms && awaySince == nil ? now : now - Self.noticeGrace
    let items = agenda.filter { item in
      guard item.start > cutoff else { return false }
      switch item {
      case .task(let task): return !task.done && task.id != draftID && !isPartOfFocus(task)
      case .block(let block, _):
        return !openTasks(in: block).isEmpty && current.map(block.covers) != true
      case .event: return false
      }
    }
    let steps = Set(
      withoutSteps(items.compactMap { if case .task(let task) = $0 { task } else { nil } }).map(\.id))
    return items.compactMap { item in
      if case .task(let task) = item, !steps.contains(task.id) { return nil }
      return Notice(
        id: "start:" + item.id.uuidString, title: item.label,
        body: "Time to start · " + KP.time(item.start) + "–" + KP.time(item.end),
        date: item.start + (data.alarms ? Self.noticeDelay : 0))
    }
  }
  /// The task in focus, the steps below it and the tasks above it need no notification to start.
  private func isPartOfFocus(_ task: WorkItem) -> Bool {
    guard let current else { return false }
    return contains(task.id, in: current.id) || contains(current.id, in: task.id)
  }
  private var eventNotices: [Notice] {
    guard let lead = data.notifyEvents else { return [] }
    // They may have been moved or deleted since KronPal could read them last.
    let isOutdated = noAccess.contains(.calendar)
    return agenda.compactMap { item in
      guard case .event(let event) = item, event.kind == .event, !event.allDay,
        !isOutdated || event.externalID == nil
      else { return nil }
      let date = event.start - Double(lead) * 60
      guard date > now - Self.noticeGrace else { return nil }
      return Notice(
        id: "event:" + event.id.uuidString, title: event.title,
        body: (lead == 0 ? "Now" : "In " + KP.duration(lead)) + " · " + KP.time(event.start) + "–"
          + KP.time(event.end), date: date)
    }
  }
  /// Only deadlines with a time of day, such as those from Apple Reminders.
  private var deadlineNotices: [Notice] {
    let archive = data.archive
    return data.tasks.compactMap { task in
      guard let date = task.deadline, date > now - Self.noticeGrace, !task.done,
        !archive.contains(task), task.id != draftID, let time = dueTime(task)
      else { return nil }
      return Notice(
        id: "due:" + task.id.uuidString, title: task.title, body: "Due at " + time, date: date)
    }
  }
}

/// Keeps the notifications waiting in the system the same as the plan.
final class Notifier {
  private let store: Store
  private let service: any NoticeService
  /// What to notify about. iPhone and Apple Watch add to what the Mac has.
  private let wanted: (Store) -> [Notice]
  /// What the system has, by ID. Nil until the first update, as it may still have old ones.
  private var waiting: [String: Notice]?
  private var next = Date.distantPast
  init(
    _ store: Store, _ service: any NoticeService,
    wanted: @escaping (Store) -> [Notice] = { $0.notices }
  ) {
    self.store = store
    self.service = service
    self.wanted = wanted
  }
  /// Runs every second, but only looks again after a change or when something is due.
  func update() {
    if store.noticesReset {
      store.noticesReset = false
      waiting = nil
      return refresh()
    }
    guard store.noticesChanged || store.now >= next else { return }
    refresh()
  }
  /// Before quitting, waits a moment until the system has the last changes.
  func finish() {
    refresh()
    let sent = DispatchSemaphore(value: 0)
    service.flush { sent.signal() }
    _ = sent.wait(timeout: .now() + 1)
  }
  private func refresh() {
    store.noticesChanged = false
    let notices = wanted(store)
    if waiting == nil { service.removeAll() }
    let old = waiting ?? [:]
    let new = Dictionary(uniqueKeysWithValues: notices.map { ($0.id, $0) })
    waiting = new
    // Tasks leave the list when they start, just before their notification would arrive.
    next =
      (notices.map { $0.date - Store.noticeDelay }.filter { $0 > store.now }
      + notices.map(\.date).filter { $0 > store.now }).min() ?? .distantFuture
    // The rest of a long list moves up over time, and days change.
    next = min(next, store.now + 3600)
    let gone = old.keys.filter { new[$0] == nil }.sorted()
    if !gone.isEmpty { service.remove(gone) }
    for notice in notices where old[notice.id] != notice {
      // Too late for one that is new or was moved. Its old time does not count any more either.
      guard notice.date > store.now else {
        if old[notice.id].map({ $0.date != notice.date }) == true { service.remove([notice.id]) }
        continue
      }
      service.add(notice) { [weak self] in self?.failed(notice) }
    }
  }
  /// Tries it again later, and before quitting.
  private func failed(_ notice: Notice) {
    guard waiting?[notice.id] == notice else { return }
    waiting?[notice.id] = nil
    // It could still have the one this was meant to replace.
    service.remove([notice.id])
    next = min(next, store.now + 300)
  }
}

final class SystemNotices: NSObject, NoticeService, UNUserNotificationCenterDelegate {
  enum Access { case unknown, allowed, denied }
  static let shared = SystemNotices()
  private var center: UNUserNotificationCenter { .current() }

  /// Runs when a button of a notification was pressed, with its category, the button and what it is
  /// about.
  var onAction: (_ category: String, _ action: String, _ subject: UUID?, _ timer: UUID?) -> Void = { _, _, _, _ in }

  func start(categories: Set<UNNotificationCategory> = []) {
    center.delegate = self
    if !categories.isEmpty { center.setNotificationCategories(categories) }
  }
  func access() async -> Access {
    switch await center.notificationSettings().authorizationStatus {
    case .notDetermined: .unknown
    case .denied: .denied
    default: .allowed
    }
  }
  func request() async -> Access {
    _ = try? await center.requestAuthorization(options: [.alert, .sound])
    return await access()
  }

  func removeAll() { center.removeAllPendingNotificationRequests() }
  func remove(_ ids: [String]) {
    center.removePendingNotificationRequests(withIdentifiers: ids)
  }
  func flush(_ done: @escaping @Sendable () -> Void) {
    center.getPendingNotificationRequests { _ in done() }
  }
  func add(_ notice: Notice, failed: @escaping @MainActor @Sendable () -> Void) {
    let content = UNMutableNotificationContent()
    content.title = notice.title
    content.body = notice.body
    content.sound = .default
    if let category = notice.category {
      content.categoryIdentifier = category
      content.userInfo = ["subject": notice.subject, "timer": notice.timer]
        .compactMapValues { $0?.uuidString }
      #if !os(macOS)
        content.interruptionLevel = .timeSensitive
      #endif
    }
    // An exact moment, also when the time zone changes while KronPal is closed.
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    var time = calendar.dateComponents(
      [.year, .month, .day, .hour, .minute, .second], from: notice.date)
    time.calendar = calendar
    time.timeZone = .gmt
    center.add(
      UNNotificationRequest(
        identifier: notice.id, content: content,
        trigger: UNCalendarNotificationTrigger(dateMatching: time, repeats: false))
    ) { error in
      if error != nil { Task { @MainActor in failed() } }
    }
  }
  /// Also shows them while KronPal is in front, where nothing else tells about events.
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    // The alarm already rings for the end of the timer.
    notification.request.content.categoryIdentifier == "time-up" ? [] : [.banner, .list, .sound]
  }
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
  ) async {
    let category = response.notification.request.content.categoryIdentifier
    let action = response.actionIdentifier
    let info = response.notification.request.content.userInfo
    let subject = (info["subject"] as? String).flatMap(UUID.init)
    let timer = (info["timer"] as? String).flatMap(UUID.init)
    await MainActor.run { onAction(category, action, subject, timer) }
  }
}
