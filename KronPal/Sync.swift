import Foundation

/// Apple Calendar and Apple Reminders are connected separately, each with its own permission.
nonisolated enum SyncKind: String, Codable, CaseIterable { case calendar, reminders }

/// A calendar in Apple Calendar or a list in Apple Reminders.
nonisolated struct SyncSource: Codable, Identifiable, Equatable {
  var id: String
  var kind: SyncKind
  var title: String
  /// The account it belongs to, such as iCloud.
  var account: String
  /// Its color in Apple's app as 0xRRGGBB.
  var color: Int
}
nonisolated struct SyncSettings: Codable, Equatable {
  var enabled: Set<SyncKind> = []
  /// As of the last sync, so colors are right before the next one.
  var sources: [SyncSource] = []
  /// Turned off by the user. Anything new in Apple's apps syncs by default.
  var excluded: Set<String> = []
  /// Colors picked here. Everything else uses the color from Apple's app.
  var colors: [String: Hue] = [:]
  /// Events are only loaded up to here. Later days may look empty although they are not.
  var eventsUntil: Date?
  /// The reminders seen on this device: their ID here and the one they have everywhere. Nil before
  /// the first sync that knew the difference.
  var reminderIDs: [String: String]?

  func includes(_ kind: SyncKind, _ source: String?) -> Bool {
    enabled.contains(kind) && source.map(excluded.contains) != true
  }
}

nonisolated extension WorkItem {
  /// Each device imports reminders itself, so a reminder has to become the same task on all of them.
  static func id(reminder key: String) -> UUID { UUID(stable: "reminder:" + key) }
}

nonisolated extension Journal {
  /// Switches to the IDs reminders have on all devices, where a link still uses another one.
  /// Returns the tasks that got a new ID themselves.
  mutating func renameReminders(_ ids: [String: String]) -> Set<UUID> {
    var replaced: Set<UUID> = []
    for (local, key) in ids {
      for old in Set([sync.reminderIDs?[local], local].compactMap { $0 }) where old != key {
        if hiddenReminders.remove(old) != nil { hiddenReminders.insert(key) }
        guard !tasks.contains(where: { $0.reminderID == key }),
          let i = tasks.firstIndex(where: { $0.reminderID == old })
        else { continue }
        tasks[i].reminderID = key
        // Imported by a version that gave out random IDs.
        let (from, to) = (tasks[i].id, WorkItem.id(reminder: key))
        guard sync.reminderIDs == nil, !tasks.contains(where: { $0.id == to }) else { continue }
        replaced.insert(from)
        tasks[i].id = to
        for n in tasks.indices where tasks[n].parentID == from { tasks[n].parentID = to }
        for n in log.indices where log[n].taskID == from { log[n].taskID = to }
        if session?.taskID == from { session?.taskID = to }
        if session?.stepID == from { session?.stepID = to }
      }
    }
    return replaced
  }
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
  func isSyncedReminder(_ task: WorkItem) -> Bool {
    task.reminderID != nil && data.sync.includes(.reminders, task.listID)
  }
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
    guard let id = item.reminderID, isSyncedReminder(item) else { return }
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
        let (sources, reminders, ids) = try await service.reminders()
        guard connecting || connected(kind) else { return nil }
        apply(sources, reminders, ids)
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
    copy.events += Self.identified(events)
    copy.removeUnsynced()
    data = copy
  }
  /// Gives events the same ID each time they are loaded.
  private static func identified(_ events: [Appointment]) -> [Appointment] {
    var seen: [String: Int] = [:]
    return events.map { event in
      let name =
        "event:\(event.calendarID ?? ""):\(event.externalID ?? ""):"
        + "\(DateFormat.milliseconds(event.start))"
      seen[name, default: 0] += 1
      var copy = event
      copy.id = UUID(stable: name + ":\(seen[name]!)")
      return copy
    }
  }
  private func apply(
    _ sources: [SyncSource], _ reminders: [WorkItem], _ ids: [String: String]
  ) {
    var renamed = data
    let replaced = renamed.renameReminders(ids)
    // Reminders missing here can still be on their way to this device. Only one that was here
    // before was deleted.
    let before = data.sync.reminderIDs.map { Set($0.values) }
    renamed.sync.reminderIDs = ids
    if !replaced.isEmpty {
      guard commit(renamed, replaced: replaced) else { return }
      history = UndoHistory()
    }
    data = renamed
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
      } else if let id = item.reminderID, wanted(item), !item.done,
        !copy.hiddenReminders.contains(id)
      {
        var item = item
        item.id = WorkItem.id(reminder: id)
        if let i = copy.tasks.firstIndex(where: { $0.id == item.id }) {
          // It was gone for a while, and its task was kept.
          copy.tasks[i].reminderID = id
          copy.tasks[i].listID = item.listID
          copy.tasks[i].title = item.title
          copy.tasks[i].done = item.done
          copy.tasks[i].deadline = item.deadline
        } else {
          copy.tasks.append(item)
        }
      }
    }
    // Reminders deleted in Apple Reminders: keep anything the user worked on or planned here.
    let known = Set(reminders.compactMap(\.reminderID))
    func isGone(_ key: String) -> Bool { !known.contains(key) && before?.contains(key) != false }
    let used = Set(
      copy.log.map(\.taskID) + copy.tasks.compactMap(\.parentID)
        + [copy.session?.taskID].compactMap { $0 })
    copy.tasks.removeAll {
      $0.reminderID.map(isGone) == true && $0.start == nil
        && !used.contains($0.id)
    }
    for i in copy.tasks.indices
    where copy.tasks[i].reminderID.map(isGone) == true {
      copy.tasks[i].reminderID = nil
      copy.tasks[i].listID = nil
    }
    copy.removeUnsynced()
    data = copy
  }
}
