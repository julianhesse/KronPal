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
  /// Whether events can be added and changed. Nil before the first sync that knew.
  var isWritable: Bool?
  /// Where Apple Calendar puts new events.
  var isDefault: Bool?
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
  /// Reminders completed or reopened here that Apple Reminders does not know about yet, because it
  /// did not accept that or because their list is off. Optional, as settings saved by older versions
  /// do not have it.
  var unsent: Set<String>?

  func includes(_ kind: SyncKind, _ source: String?) -> Bool {
    enabled.contains(kind) && source.map(excluded.contains) != true
  }
}

nonisolated extension WorkItem {
  /// Each device imports reminders itself, so a reminder has to become the same task on all of them.
  static func id(reminder key: String) -> UUID { UUID(stable: "reminder:" + key) }

  /// What Apple Reminders decides about.
  fileprivate mutating func takeOver(_ reminder: WorkItem) {
    title = reminder.title
    deadline = reminder.deadline
    // Completed here, Reminders notes a slightly different time. Any other time means that it was
    // reopened and finished again.
    let isSame =
      if let completed, let other = reminder.completed {
        abs(completed.timeIntervalSince(other)) < 60
      } else {
        completed != nil
      }
    if reminder.done != done || !isSame { setDone(reminder.done, at: reminder.completed) }
  }
}

nonisolated extension Journal {
  /// Switches to the IDs reminders have on all devices, where a link still uses another one.
  /// Returns the tasks that got a new ID themselves.
  mutating func renameReminders(_ ids: [String: String]) -> Set<UUID> {
    var replaced: Set<UUID> = []
    var linked = Set(tasks.compactMap(\.reminderID))
    for (local, key) in ids {
      for old in Set([sync.reminderIDs?[local], local].compactMap { $0 }) where old != key {
        if hiddenReminders.remove(old) != nil { hiddenReminders.insert(key) }
        if sync.unsent?.remove(old) != nil { sync.unsent?.insert(key) }
        guard linked.contains(old), !linked.contains(key),
          let i = tasks.firstIndex(where: { $0.reminderID == old })
        else { continue }
        tasks[i].reminderID = key
        linked.insert(key)
        if !tasks.contains(where: { $0.reminderID == old }) { linked.remove(old) }
        // Imported by a version that gave out random IDs.
        let (from, to) = (tasks[i].id, WorkItem.id(reminder: key))
        guard sync.reminderIDs == nil, !tasks.contains(where: { $0.id == to }) else { continue }
        replaced.insert(from)
        tasks[i].id = to
        for n in tasks.indices where tasks[n].parentID == from { tasks[n].parentID = to }
        for n in log.indices where log[n].taskID == from { log[n].taskID = to }
        if session?.taskID == from { session?.taskID = to }
        if let timer = left.removeValue(forKey: from) { left[to] = timer }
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
    removeImports { !sync.includes(.reminders, $0.listID) }
  }
  /// Removes these reminders, except those the user planned, organized or worked on here, or
  /// completed without Apple Reminders knowing.
  mutating func removeImports(where isUnwanted: (WorkItem) -> Bool) {
    let used = Set(
      log.map(\.taskID) + tasks.compactMap(\.parentID) + [session?.taskID].compactMap { $0 })
    tasks.removeAll {
      $0.reminderID != nil && $0.start == nil && $0.projectID == nil && $0.parentID == nil
        && $0.estimate == WorkItem.defaultEstimate && $0.notes.isEmpty && $0.tags.isEmpty
        && !$0.important && !used.contains($0.id)
        && sync.unsent?.contains($0.reminderID ?? "") != true && isUnwanted($0)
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
    await sync(kind, connecting: true)
  }
  /// Refreshes existing connections without ever prompting.
  func refreshConnection() async {
    checkAccess()
    for kind in SyncKind.allCases where connected(kind) && service.authorized(kind) {
      await sync(kind, connecting: false)
    }
  }
  /// The user is back, perhaps from System Settings. Only loads again when there is a reason to.
  func cameBack() async {
    let before = noAccess
    checkAccess()
    if hasUnsent || !before.isSubset(of: noAccess) { await refreshConnection() }
  }
  /// Notices when macOS took the access away or gave it back. What was loaded before stays.
  func checkAccess() {
    let now = Set(SyncKind.allCases.filter { connected($0) && !service.authorized($0) })
    toldNoAccess.formIntersection(now)
    // Trying again could not work, so there is nothing else to say.
    for kind in now { syncErrors[kind] = nil }
    if now != noAccess { noAccess = now }
  }
  func disconnect(_ kind: SyncKind) {
    finishDetails()
    var copy = data
    copy.sync.enabled.remove(kind)
    copy.removeUnsynced()
    data = copy
    syncErrors[kind] = nil
    checkAccess()
  }
  /// Turning a source off takes effect right away. Turning it on needs a refresh to load its items.
  func setSynced(_ source: SyncSource, _ on: Bool) {
    finishDetails()
    var copy = data
    if on { copy.sync.excluded.remove(source.id) } else { copy.sync.excluded.insert(source.id) }
    copy.removeUnsynced()
    data = copy
  }
  /// Writes a completion back to Apple Reminders. While its list is off, it is only remembered.
  func syncCompletion(_ item: WorkItem) {
    guard let id = item.reminderID else { return }
    guard isSyncedReminder(item) else {
      // The second change takes the first one back, so there is nothing left to send.
      return setUnsent(id, data.sync.unsent?.contains(id) != true)
    }
    writes[.reminders, default: 0] += 1
    do {
      try service.setCompleted(id, local: localID(id), item.done, at: item.completed)
      if data.sync.unsent?.contains(id) == true { setUnsent(id, false) }
    } catch {
      setUnsent(id, true)
      syncErrors[.reminders] = CalendarFailure.unsent(item.title).localizedDescription
      toldNoAccess.remove(.reminders)
      checkAccess()
    }
  }
  /// As of the last refresh whose answer counted, like everything else that is shown.
  private func localID(_ id: String) -> String? {
    data.sync.reminderIDs?.first { $0.value == id }?.key
  }
  private func setUnsent(_ id: String, _ on: Bool) {
    var ids = data.sync.unsent ?? []
    if on { ids.insert(id) } else { ids.remove(id) }
    data.sync.unsent = ids.isEmpty ? nil : ids
  }
  /// Whether there is something to send that Apple Reminders could accept now.
  var hasUnsent: Bool {
    guard let unsent = data.sync.unsent, service.authorized(.reminders) else { return false }
    return data.tasks.contains { isSyncedReminder($0) && unsent.contains($0.reminderID ?? "") }
  }
  /// Tries completions again that failed before or had to wait for their list. What the user did
  /// here counts until it worked, so a refresh does not take it back. Returns the title of one that
  /// still fails.
  private func sendAgain(_ reminders: inout [WorkItem], _ repeating: Set<String>) -> String? {
    guard let unsent = data.sync.unsent else { return nil }
    var failed: String?
    var rest: Set<String> = []
    for i in reminders.indices {
      guard let id = reminders[i].reminderID, unsent.contains(id),
        let task = data.tasks.first(where: { $0.reminderID == id }),
        task.done != reminders[i].done
      else { continue }
      if data.sync.excluded.contains(reminders[i].listID ?? "") {
        rest.insert(id)
        continue
      }
      // It moved on to the next time elsewhere, which is not the one that was completed here.
      if repeating.contains(id), task.done, task.deadline != reminders[i].deadline { continue }
      do {
        try service.setCompleted(id, local: localID(id), task.done, at: task.completed)
      } catch {
        rest.insert(id)
        failed = failed ?? task.title
      }
      reminders[i].setDone(task.done, at: task.completed)
    }
    data.sync.unsent = rest.isEmpty ? nil : rest
    return failed
  }

  /// Loads again when something was written in the meantime. The answer is from before then.
  /// Nil when a later load has started, as that one knows more.
  private func fresh<T>(_ kind: SyncKind, _ load: () async throws -> T) async throws -> T? {
    loads[kind, default: 0] += 1
    let turn = loads[kind]
    while true {
      let before = writes[kind]
      let result: T
      do { result = try await load() } catch {
        guard loads[kind] == turn else { return nil }
        throw error
      }
      guard loads[kind] == turn else { return nil }
      if writes[kind] == before { return result }
    }
  }
  func loadEvents() async {
    checkAccess()
    // Asking for the events could show a prompt.
    guard connected(.calendar), service.authorized(.calendar) else { return }
    await sync(.calendar, connecting: false)
  }
  /// Loads one of the apps. Only this replaces its error, and only when the answer counts.
  private func sync(_ kind: SyncKind, connecting: Bool) async {
    do {
      var failure: CalendarFailure?
      switch kind {
      case .calendar:
        let end = day(366)
        let from = day(-365)
        guard
          let (sources, events) = try await fresh(
            kind, { try await service.events(from: from, to: end) })
        else { return }
        // It may have been turned off while loading.
        guard connecting || connected(kind) else { return }
        // Without access there are no events, which does not mean that they were deleted.
        guard service.authorized(kind) else { throw CalendarFailure.denied(kind) }
        apply(sources, events, until: end)
      case .reminders:
        guard
          let (sources, reminders, ids, repeating) = try await fresh(
            kind, { try await service.reminders() })
        else { return }
        guard connecting || connected(kind) else { return }
        guard service.authorized(kind) else { throw CalendarFailure.denied(kind) }
        failure = apply(sources, reminders, ids, repeating).map(CalendarFailure.unsent)
      }
      syncErrors[kind] = failure?.localizedDescription
      checkAccess()
    } catch {
      guard connecting || connected(kind) else { return }
      syncErrors[kind] = error.localizedDescription
      checkAccess()
    }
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
      let name = event.stableName
      seen[name, default: 0] += 1
      return event.identified(seen[name]!)
    }
  }
  /// Returns the title of a task whose completion Apple Reminders still does not accept.
  private func apply(
    _ sources: [SyncSource], _ loaded: [WorkItem], _ ids: [String: String],
    _ repeating: Set<String>
  ) -> String? {
    var reminders = loaded
    // What is being typed about a reminder can be all that keeps it. Other changes in Apple's apps
    // do not interrupt the typing.
    if removesReminder(besides: reminders) { finishDetails() }
    var renamed = data
    let replaced = renamed.renameReminders(ids)
    // Reminders missing here can still be on their way to this device. Only one that was here
    // before was deleted.
    let before = data.sync.reminderIDs.map { Set($0.values) }
    renamed.sync.reminderIDs = ids
    if !replaced.isEmpty {
      guard commit(renamed, replaced: replaced) else { return nil }
      history = UndoHistory()
    }
    data = renamed
    let failed = sendAgain(&reminders, repeating)
    let excluded = data.sync.excluded
    func wanted(_ item: WorkItem) -> Bool { item.listID.map(excluded.contains) != true }
    var linked: [String: Int] = [:]
    for (i, task) in data.tasks.enumerated().reversed() {
      if let id = task.reminderID { linked[id] = i }
    }
    let renewed = renewed(
      reminders.filter(wanted), repeating: repeating, linked: linked, before: before)
    // Finished in Apple Reminders while it was in focus here: keep the time, end the session.
    if let current,
      renewed.contains(current.id)
        || reminders.contains(where: {
          $0.done && $0.reminderID == current.reminderID && wanted($0)
        })
    {
      finishSession()
      lastCompleted = current
    }
    history.forgetCompletion(of: renewed)
    var copy = data
    copy.sync.enabled.insert(.reminders)
    copy.sync.sources.removeAll { $0.kind == .reminders }
    copy.sync.sources += sources
    var indices = Dictionary(firstWins: copy.tasks.enumerated().map { ($1.id, $0) })
    for item in reminders {
      if let id = item.reminderID, let i = linked[id], copy.tasks[i].reminderID == id {
        // Reminders can move between lists, so this is kept up to date even for excluded ones.
        copy.tasks[i].listID = item.listID
        guard wanted(item) else { continue }
        copy.tasks[i].takeOver(item)
      } else if let id = item.reminderID, wanted(item), !item.done,
        !copy.hiddenReminders.contains(id)
      {
        var item = item
        item.id = WorkItem.id(reminder: id)
        if let i = indices[item.id] {
          // It was gone for a while, and its task was kept.
          linked[id] = i
          copy.tasks[i].reminderID = id
          copy.tasks[i].listID = item.listID
          copy.tasks[i].takeOver(item)
        } else {
          (linked[id], indices[item.id]) = (copy.tasks.count, copy.tasks.count)
          copy.tasks.append(item)
        }
      }
    }
    // Reminders deleted in Apple Reminders: keep anything the user worked on or planned here.
    let known = Set(reminders.compactMap(\.reminderID))
    func isGone(_ key: String) -> Bool { !known.contains(key) && before?.contains(key) != false }
    copy.removeImports { $0.reminderID.map(isGone) == true }
    for i in copy.tasks.indices
    where copy.tasks[i].reminderID.map(isGone) == true {
      copy.tasks[i].reminderID = nil
      copy.tasks[i].listID = nil
    }
    copy.removeUnsynced()
    for id in copy.startOver(renewed, now: now) { finishedTimers[id] = nil }
    copy.forgetFinishedCountdowns()
    data = copy
    forgetReopenedTimers()
    return failed
  }
  /// Whether a reminder shown here was deleted or moved to a list that is not synced.
  private func removesReminder(besides reminders: [WorkItem]) -> Bool {
    let lists = Dictionary(firstWins: reminders.map { ($0.reminderID, $0.listID) })
    let before = data.sync.reminderIDs.map { Set($0.values) }
    return data.tasks.contains { task in
      guard let id = task.reminderID, isSyncedReminder(task) else { return false }
      // One that was never here can still be on its way.
      guard let list = lists[id] else { return before?.contains(id) != false }
      return !data.sync.includes(.reminders, list)
    }
  }
  /// Tasks of repeating reminders that were completed and are open again for the next time, as Apple
  /// keeps using the same reminder.
  private func renewed(
    _ reminders: [WorkItem], repeating: Set<String>, linked: [String: Int], before: Set<String>?
  ) -> Set<UUID> {
    nonisolated struct Round: Hashable {
      let title: String, list: String?, deadline: Date?
      init(_ item: WorkItem) { (title, list, deadline) = (item.title, item.listID, item.deadline) }
    }
    // Apple also adds a finished copy, which tells a new round from a later deadline.
    let finished = Set(
      reminders.filter {
        $0.done && $0.reminderID.map { before?.contains($0) == false } == true
      }.map(Round.init))
    // With two that look the same, it could be a copy of either. Better keep a plan than lose one.
    let alike = Dictionary(
      linked.values.map { (Round(data.tasks[$0]), 1) }, uniquingKeysWith: +)
    var result: Set<UUID> = []
    for item in reminders where !item.done {
      guard let key = item.reminderID, repeating.contains(key), let due = item.deadline,
        let task = linked[key].map({ data.tasks[$0] }) ?? task(WorkItem.id(reminder: key)),
        let old = task.deadline, due > old
      else { continue }
      let round = Round(task)
      if task.done || finished.contains(round) && alike[round, default: 0] < 2 {
        result.insert(task.id)
      }
    }
    return result
  }
}

nonisolated extension Journal {
  /// Like checking off a habit: the plan was for the last time, and the subtasks are to do again.
  /// Returns them with everything below them.
  fileprivate mutating func startOver(_ ids: Set<UUID>, now: Date) -> Set<UUID> {
    guard !ids.isEmpty else { return [] }
    var below = ids
    while true {
      let count = below.count
      for task in tasks where task.parentID.map(below.contains) == true { below.insert(task.id) }
      if below.count == count { break }
    }
    for id in below { left[id] = nil }
    for i in tasks.indices where below.contains(tasks[i].id) {
      // Subtasks can be reminders of their own.
      guard ids.contains(tasks[i].id) || tasks[i].done && tasks[i].reminderID == nil else { continue }
      tasks[i].setDone(false)
      tasks[i].start = nil
      tasks[i].duration = nil
      tasks[i].touched = now
    }
    return below
  }
}
