import Combine
import Foundation
import SwiftUI
import WidgetKit

#if os(iOS)
  import EventKit
#endif

/// Runs the store on iPhone and Apple Watch: keeps time while the app is open, and passes changes on
/// to widgets, notifications and the other device.
@Observable final class MobileHost {
  static let shared = MobileHost()
  let store: Store
  @ObservationIgnored private var ticker: Timer?
  @ObservationIgnored private var notifier: Notifier?
  @ObservationIgnored private var link: DeviceLink?
  /// What widgets were told last.
  @ObservationIgnored private var published: Publication?
  /// Writing that failed is not tried again every second.
  @ObservationIgnored private var nextPublish = Date.distantPast
  @ObservationIgnored private var silences: [Silence] = []
  @ObservationIgnored private var asked = false
  @ObservationIgnored private var changes: Set<AnyCancellable> = []
  /// The demo leaves widgets and the Dynamic Island to the real app, unless it is about them.
  @ObservationIgnored private let isOutside: Bool
  #if os(iOS)
    @ObservationIgnored private let island = TimerIsland()
  #endif

  /// Widgets look different on another day, so that counts as well.
  private struct Publication: Equatable {
    var journal: Journal
    var finished: UUID?
    var day: Date
    var zone: TimeZone
  }

  private init() {
    let store = Store.launch()
    self.store = store
    isOutside = store.storageURL != nil || CommandLine.arguments.contains("--widgets")
    store.onComplete = { [weak store] in
      guard let data = store?.data else { return }
      Feedback.completed($0, finished: $1?.milestone, style: data.sounds ? data.soundStyle : nil)
    }
    store.onReminder = { [weak store] in
      if let sound = store?.data.reminderSound { Feedback.play(sound) }
    }
    store.onAlarm = { [weak store] ringing in
      guard let store else { return }
      if !ringing {
        Feedback.stopAlarm()
      } else if store.data.alarmSounds {
        Feedback.play(store.data.alarmSound)
      }
    }
    connect()
    PlanBridge.connect { [weak self] action in
      guard let self else { return }
      reopen()
      guard !store.isBroken else { return }
      #if os(iOS)
        switch action {
        case .dismissLeave(let event), .pause(_, let event): island.dismissLeave(event, store)
        default: break
        }
      #endif
      store.perform(action)
      // What was pressed can be out of date, so it is drawn again in any case.
      published = nil
      update()
    }
    let center = NotificationCenter.default
    center.publisher(for: .NSSystemTimeZoneDidChange).receive(on: RunLoop.main)
      .sink { [weak self] _ in MainActor.assumeIsolated { self?.travel() } }.store(in: &changes)
    #if os(iOS)
      center.publisher(for: .EKEventStoreChanged).debounce(for: .seconds(1), scheduler: RunLoop.main)
        .sink { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }.store(in: &changes)
    #endif
  }
  /// What only works with saved data.
  private func connect() {
    guard store.isSaved, notifier == nil else { return }
    store.restoreSilences()
    silences = store.silences
    SystemNotices.shared.start(categories: NoticeKind.categories)
    SystemNotices.shared.onAction = { [weak self] in
      self?.store.answer($0, $1, about: $2, timer: $3)
      self?.update()
    }
    notifier = Notifier(store, SystemNotices.shared) { $0.mobileNotices }
    link = DeviceLink(store) { [weak self] in self?.update() }
    store.onSave = { [weak self] in self?.link?.changed() }
  }

  /// Once the app is on screen.
  func begin() {
    reopen()
    travel()
    store.tick()
    update()
    guard ticker == nil else { return }
    let ticker = Timer(timeInterval: 1, repeats: true) { _ in
      MainActor.assumeIsolated { MobileHost.shared.tick() }
    }
    ticker.tolerance = 0.1
    RunLoop.main.add(ticker, forMode: .common)
    self.ticker = ticker
    refresh()
    link?.changed()
  }
  /// The system can end the app at any time from here on.
  func end() {
    ticker?.invalidate()
    ticker = nil
    store.finishEditing()
    store.save()
    update()
  }
  private func tick() {
    store.tick()
    store.checkAlarm()
    update()
    askForNotifications()
  }
  /// Tries again when the data could not be opened at launch.
  func reopen() {
    guard store.isBroken else { return }
    store.reopen()
    connect()
  }
  /// Starts again from a backup. What could not be opened is kept beside it.
  func recover(from backup: URL) throws {
    try store.recover(from: backup)
    connect()
    update()
  }
  #if os(watchOS)
    /// Starts empty, and the iPhone sends everything to what is a new watch for it.
    func startOver() throws {
      guard store.isBroken, let file = store.storageURL else { return }
      try Database.recover(Journal(), at: file, calendar: store.calendar, now: store.clock.read)
      reopen()
      update()
    }
  #endif
  /// Days begin at midnight where the user is.
  private func travel() {
    NSTimeZone.resetSystemTimeZone()
    guard store.calendar.timeZone != TimeZone.current else { return }
    store.use(.current)
    store.noticesChanged = true
    refresh()
    update()
  }
  /// Loads events and reminders again, which can change in Apple's apps at any time.
  private func refresh() {
    Task {
      await store.refreshConnection()
      update()
    }
  }
  /// The end of a timer is the first thing worth a notification, so that is when to ask. The device
  /// that did not start it stays quiet.
  private func askForNotifications() {
    guard !asked, notifier != nil, store.running, store.ownsTimer, store.data.alarms else { return }
    asked = true
    Task {
      guard await SystemNotices.shared.access() == .unknown,
        await SystemNotices.shared.request() == .allowed
      else { return }
      store.noticesReset = true
    }
  }

  /// Tells everyone outside of the app what changed.
  func update() {
    // An empty plan that only could not be opened is nothing to show.
    guard !store.isBroken else { return }
    notifier?.update()
    if notifier != nil, store.silences != silences {
      silences = store.silences
      store.saveSilences(silences)
    }
    guard isOutside else { return }
    #if os(iOS)
      island.update(store)
    #endif
    var journal = store.data
    // Saved every minute, but nobody else needs it.
    journal.session?.seen = nil
    let new = Publication(
      journal: journal, finished: store.lastCompleted?.id, day: store.today,
      zone: store.calendar.timeZone)
    guard new != published, Date() >= nextPublish else { return }
    do {
      try PlanSnapshot(store).write()
      published = new
    } catch {
      nextPublish = Date() + 60
      return
    }
    WidgetCenter.shared.reloadAllTimelines()
  }
}

extension Store {
  /// The saved data could not be opened. Nothing that is entered now could be kept.
  var isBroken: Bool { storageURL != nil && !isSaved }
}
