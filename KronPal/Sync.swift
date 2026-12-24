import Foundation

/// Apple Calendar and Apple Reminders are connected separately, each with its own permission.
enum SyncKind: String, Codable, CaseIterable { case calendar, reminders }

/// A calendar in Apple Calendar or a list in Apple Reminders.
struct SyncSource: Codable, Identifiable, Equatable {
  var id: String
  var kind: SyncKind
  var title: String
  /// The account it belongs to, such as iCloud.
  var account: String
  /// Its color in Apple's app as 0xRRGGBB.
  var color: Int
}
struct SyncSettings: Codable, Equatable {
  var enabled: Set<SyncKind> = []
  /// As of the last sync, so colors are right before the next one.
  var sources: [SyncSource] = []
  /// Turned off by the user. Anything new in Apple's apps syncs by default.
  var excluded: Set<String> = []
  /// Colors picked here. Everything else uses the color from Apple's app.
  var colors: [String: Hue] = [:]
  /// Events are only loaded up to here. Later days may look empty although they are not.
  var eventsUntil: Date?

  func includes(_ kind: SyncKind, _ source: String?) -> Bool {
    enabled.contains(kind) && source.map(excluded.contains) != true
  }
}

extension Journal {
  /// Removes synced items that are no longer wanted. Reminders the user planned or worked on stay,
  /// and stay linked, so turning their list on again does not import them twice.
  mutating func removeUnsynced() {
    let sync = sync
    events.removeAll { $0.externalID != nil && !sync.includes(.calendar, $0.calendarID) }
    let used = Set(
      log.map(\.taskID) + tasks.compactMap(\.parentID) + [session?.taskID].compactMap { $0 })
    let estimate = WorkItem.defaultEstimate
    tasks.removeAll {
      $0.reminderID != nil && !sync.includes(.reminders, $0.listID) && $0.start == nil
        && $0.projectID == nil && $0.parentID == nil && $0.estimate == estimate
        && !used.contains($0.id)
    }
  }
}

extension Store {
  func connected(_ kind: SyncKind) -> Bool { data.sync.enabled.contains(kind) }
  func sources(_ kind: SyncKind) -> [SyncSource] { data.sync.sources.filter { $0.kind == kind } }
  func source(_ id: String?) -> SyncSource? {
    id.flatMap { id in data.sync.sources.first { $0.id == id } }
  }

  /// Turns syncing on for one app and asks for access if needed.
  func connect(_ kind: SyncKind) async {
    errorMessage = await sync(kind, connecting: true)?.localizedDescription
  }
  /// Refreshes existing connections without ever prompting.
  func refreshConnection() async {
    let kinds = SyncKind.allCases.filter { connected($0) && service.authorized($0) }
    guard !kinds.isEmpty else { return }
    var failure: Error?
    for kind in kinds {
      let error = await sync(kind, connecting: false)
      failure = failure ?? error
    }
    errorMessage = failure?.localizedDescription
  }
  func disconnect(_ kind: SyncKind) {
    var copy = data
    copy.sync.enabled.remove(kind)
    copy.removeUnsynced()
    data = copy
  }
  /// Turning a source off takes effect right away. Turning it on needs a refresh to load its items.
  func setSynced(_ source: SyncSource, _ on: Bool) {
    var copy = data
    if on { copy.sync.excluded.remove(source.id) } else { copy.sync.excluded.insert(source.id) }
    copy.removeUnsynced()
    data = copy
  }
  /// Writes a completion back to Apple Reminders, unless its list is not synced.
  func syncCompletion(_ item: WorkItem) {
    guard let id = item.reminderID, data.sync.includes(.reminders, item.listID) else { return }
    do { try service.setCompleted(id, item.done) } catch {
      errorMessage = error.localizedDescription
    }
  }

  private func sync(_ kind: SyncKind, connecting: Bool) async -> Error? {
    do {
      switch kind {
      case .calendar:
        let end = day(366)
        let (sources, events) = try await service.events(from: day(-365), to: end)
        // It may have been turned off while loading.
        guard connecting || connected(kind) else { return nil }
        apply(sources, events, until: end)
      case .reminders:
        let (sources, reminders) = try await service.reminders()
        guard connecting || connected(kind) else { return nil }
        apply(sources, reminders)
      }
      return nil
    } catch { return error }
  }
  private func apply(_ sources: [SyncSource], _ events: [Appointment], until end: Date) {
    var copy = data
    copy.sync.eventsUntil = end
    copy.sync.enabled.insert(.calendar)
    copy.sync.sources.removeAll { $0.kind == .calendar }
    copy.sync.sources += sources
    copy.events.removeAll { $0.externalID != nil }
    copy.events += events
    copy.removeUnsynced()
    data = copy
  }
  private func apply(_ sources: [SyncSource], _ reminders: [WorkItem]) {
    let excluded = data.sync.excluded
    func wanted(_ item: WorkItem) -> Bool { item.listID.map(excluded.contains) != true }
    // Finished in Apple Reminders while it was in focus here: keep the time, end the session.
    if let current,
      reminders.contains(where: { $0.done && $0.reminderID == current.reminderID && wanted($0) })
    {
      checkpoint()
      data.session = nil
      lastCompleted = current
    }
    var copy = data
    copy.sync.enabled.insert(.reminders)
    copy.sync.sources.removeAll { $0.kind == .reminders }
    copy.sync.sources += sources
    for item in reminders {
      if let id = item.reminderID, let i = copy.tasks.firstIndex(where: { $0.reminderID == id }) {
        // Reminders can move between lists, so this is kept up to date even for excluded ones.
        copy.tasks[i].listID = item.listID
        guard wanted(item) else { continue }
        copy.tasks[i].title = item.title
        copy.tasks[i].done = item.done
        copy.tasks[i].deadline = item.deadline
      } else if wanted(item), !item.done, !copy.hiddenReminders.contains(item.reminderID ?? "") {
        copy.tasks.append(item)
      }
    }
    // Reminders deleted in Apple Reminders: keep anything the user worked on or planned here.
    let known = Set(reminders.compactMap(\.reminderID))
    let used = Set(
      copy.log.map(\.taskID) + copy.tasks.compactMap(\.parentID)
        + [copy.session?.taskID].compactMap { $0 })
    copy.tasks.removeAll {
      $0.reminderID.map { !known.contains($0) } == true && $0.start == nil
        && !used.contains($0.id)
    }
    for i in copy.tasks.indices
    where copy.tasks[i].reminderID.map({ !known.contains($0) }) == true {
      copy.tasks[i].reminderID = nil
      copy.tasks[i].listID = nil
    }
    copy.removeUnsynced()
    data = copy
  }
}
