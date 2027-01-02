import Foundation

/// Backups, import, restoring deleted items and changes from other devices.
extension Store {
  private static let dailyBackups = 30
  private static let importBackups = 10
  var backupFolder: URL? {
    storageURL?.deletingLastPathComponent().appending(path: "Backups")
  }
  /// Newest first.
  var backups: [URL] {
    guard let backupFolder else { return [] }
    let files = try? FileManager.default.contentsOfDirectory(
      at: backupFolder, includingPropertiesForKeys: [.isRegularFileKey])
    return (files ?? []).filter {
      $0.pathExtension == "json"
        && (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
    }.sorted {
      $0.lastPathComponent > $1.lastPathComponent
    }
  }
  /// Keeps one backup per day, with everything as it was when the app first ran that day.
  func backUp() {
    guard let database else { return }
    let journal = withoutDraft(data)
    guard !journal.projects.isEmpty || !journal.tasks.isEmpty || !journal.notes.isEmpty
      || !journal.log.isEmpty || journal.events.contains(where: { $0.externalID == nil })
      || !journal.blocks.isEmpty || !journal.habits.isEmpty || !journal.habitLog.isEmpty
      || !journal.dismissed.isEmpty || !journal.hiddenReminders.isEmpty
      || journal.settings != Journal().settings
    else { return }
    do {
      let name = database.format.day(now) + ".json"
      if !backups.contains(where: { $0.lastPathComponent == name }) { try writeBackup(name) }
      lastBackup = today
      backupError = nil
    } catch {
      nextBackup = now.addingTimeInterval(600)
      backupError = error.localizedDescription
    }
  }
  private func writeBackup(_ name: String) throws {
    guard let database, let backupFolder else { return }
    let files = FileManager.default
    try files.createDirectory(at: backupFolder, withIntermediateDirectories: true)
    try Portable.encode(withoutDraft(data), database.format).write(
      to: backupFolder.appending(path: name), options: .atomic)
    // Anything else in there was not made by KronPal, so it stays.
    func named(_ pattern: String) -> [URL] {
      backups.filter {
        $0.lastPathComponent.range(of: "^\(pattern)\\.json$", options: .regularExpression) != nil
      }
    }
    let old =
      named("[0-9]{4}-[0-9]{2}-[0-9]{2}").dropFirst(Self.dailyBackups)
      + named("[-0-9T]{19} before import").dropFirst(Self.importBackups)
    for url in old { try files.removeItem(at: url) }
  }

  func recover(from backup: URL) throws {
    guard locked, let storageURL, database == nil else { throw DataError("Recovery is unavailable.") }
    let accessing = backup.startAccessingSecurityScopedResource()
    defer { if accessing { backup.stopAccessingSecurityScopedResource() } }
    let format = DateFormat(calendar)
    var next = try Portable.decode(Data(contentsOf: backup), format)
    next.events.removeAll { $0.externalID != nil }
    next.sync = SyncSettings()
    next.assistant = AssistantSettings()
    finishEditing()
    finishDraft("")
    if ownsTimer { checkpoint() }
    if isUnsaved, let backupFolder {
      try FileManager.default.createDirectory(at: backupFolder, withIntermediateDirectories: true)
      let copy = backupFolder.appending(path: "Edits before recovery \(UUID()).json")
      try Portable.encode(data, format).write(to: copy, options: .withoutOverwriting)
    }
    try Database.recover(next, at: storageURL, calendar: calendar, now: clock.read)
    let opened = try Database(storageURL, calendar: calendar, now: clock.read)
    let loaded = try opened.load()
    database = opened
    show(loaded)
  }

  func exportJSON(to url: URL) throws { try exportedJSON().write(to: url, options: .atomic) }
  func exportedJSON() throws -> Data {
    finishEditing()
    // Files leave out the running timer, so its time so far has to be in the log.
    if ownsTimer { checkpoint() }
    return try Portable.encode(withoutDraft(data), DateFormat(calendar))
  }
  /// Replaces all projects, tasks, time blocks, notes and logged time with those of a file. What is there now is
  /// backed up first.
  func importFile(_ url: URL) throws {
    guard let database else { throw DataError("Your data could not be loaded, see above.") }
    let accessing = url.startAccessingSecurityScopedResource()
    defer { if accessing { url.stopAccessingSecurityScopedResource() } }
    var next = try Portable.decode(Data(contentsOf: url), database.format)
    // The backup has to include what is still being typed.
    finishEditing()
    finishDraft("")
    if ownsTimer { checkpoint() }
    let time = DateFormat.instant(clock.read()).prefix(19).replacingOccurrences(of: ":", with: "-")
    try writeBackup(time + " before import.json")
    // These belong to this device or come from Apple's apps.
    next.events = next.events.filter { $0.externalID == nil }
    next.events += data.events.filter { $0.externalID != nil }
    next.sync = data.sync
    next.assistant = data.assistant
    next.dragScrollSpeed = data.dragScrollSpeed
    // Files leave out the lists, but one that is turned off here has to stay off.
    let lists = Dictionary(
      firstWins: data.tasks.compactMap { task in task.reminderID.map { ($0, task.listID) } })
    for i in next.tasks.indices {
      if let key = next.tasks[i].reminderID, let list = lists[key] { next.tasks[i].listID = list }
    }
    next.unlinkLostReminders(Set(next.tasks.map(\.id)))
    // Merging prefers longer and edited versions of an entry, so another one has to be a new entry.
    let logged = Dictionary(firstWins: data.log.map { ($0.id, $0) })
    for i in next.log.indices {
      if let old = logged[next.log[i].id],
        old.seconds > next.log[i].seconds
          || old.edited && !(next.log[i].edited && next.log[i].isSame(as: old))
      {
        next.log[i].id = UUID()
      }
    }
    try database.commit(next)
    show(next)
  }
  func restore(_ deletion: Database.Deletion) throws {
    guard let database, save() else { return }
    let before = Set(data.tasks.map(\.id))
    try database.restore(deletion)
    var next = keepingDraft(try database.load())
    next.unlinkLostReminders(Set(next.tasks.map(\.id)).subtracting(before))
    show(next)
  }
  func show(_ next: Journal) {
    history = UndoHistory()
    lastCompleted = nil
    finishedTimers = [:]
    celebration = nil
    data = next
    if case .project(let id) = screen, project(id) == nil { screen = .overview }
  }
  /// A task that is still being typed is not in the database.
  private func keepingDraft(_ next: Journal) -> Journal {
    guard let draftID, let i = data.tasks.firstIndex(where: { $0.id == draftID }) else {
      return next
    }
    var next = next
    next.tasks.insert(data.tasks[i], at: min(i, next.tasks.count))
    next.habits += data.habits.filter { $0.taskID == draftID }
    next.habitLog += data.habitLog.filter { $0.taskID == draftID }
    next.repair()
    return next
  }

  /// Takes over changes from other devices. True once they are saved here. Before that, the other
  /// device must not forget about them.
  @discardableResult func receive(_ records: [Record]) -> Bool {
    // Local changes first, so they are part of the comparison.
    guard let database, save() else { return false }
    guard !records.isEmpty else { return true }
    tick()
    var isSaved = false
    do {
      let old = data.session
      let timerChanged = try database.merge(records)
      isSaved = true
      var next = keepingDraft(try database.load())
      // Someone deleted this time elsewhere, so undo and redo must not bring it back.
      history.forgetTime(try database.deletedTime(records))
      var isLogging = false
      // The timer was started, paused or ended elsewhere. Keep the time from here up to then.
      if var old, old.since != nil, ownsTimer,
        next.session?.taskID != old.taskID
          // Saved times are rounded to milliseconds.
          || next.session?.since.map(DateFormat.milliseconds)
            != old.since.map(DateFormat.milliseconds)
      {
        var end = try timerChanged ? database.timerChange() : database.taskEnd(old.taskID)
        // Finished before it was started here, so all of the time was spent afterwards.
        if !timerChanged, let since = old.since, let time = end, time <= since { end = nil }
        // It can have stopped and gone on again before any of that arrived here.
        if let stop = next.log.stop(of: old) { end = min(end ?? stop, stop) }
        log(&old, in: &next, until: min(now, end ?? now))
        isLogging = true
      } else if next.session?.awaySince == nil, let change = try database.timerChange() {
        // One device could only guess when the work was over, while the user stopped on the other.
        let theirs = Self.entries(records)
        if let old, let id = old.id, let away = old.awaySince, timerChanged {
          isLogging = next.correct(
            data.log.filter { $0.countdownID == id }, endingAt: away, with: theirs, change: change)
        } else if let (id, away) = Self.guess(records) {
          isLogging = next.correct(
            theirs.filter { $0.countdownID == id }, endingAt: away, with: data.log, change: change)
        }
      }
      data = next
      // Loading it again takes out what overlaps, which must not be saved itself.
      if isLogging, save() { data = keepingDraft(try database.load()) }
      if case .project(let id) = screen, project(id) == nil { screen = .overview }
      forgetCompleted()
      forgetReopenedTimers()
    } catch { errorMessage = error.localizedDescription }
    return isSaved
  }
  /// Time logged by another device.
  private static func entries(_ records: [Record]) -> [Entry] {
    records.compactMap { record in
      guard record.table == Schema.time.name, record.values["deleted_at"] ?? .null == .null,
        let id = UUID(uuidString: record.id),
        let task = record.values["task_id"]?.text.flatMap(UUID.init),
        let start = record.values["started_at"]?.text.flatMap(DateFormat.instant),
        let seconds = record.values["seconds"]?.real
      else { return nil }
      return Entry(
        id: id, taskID: task, day: start, seconds: seconds, start: start,
        countdownID: record.values["countdown_id"]?.text.flatMap(UUID.init))
    }
  }
  /// The countdown another device paused because nobody seemed to be there, and since when.
  private static func guess(_ records: [Record]) -> (UUID, Date)? {
    guard let timer = records.first(where: { $0.table == Schema.timer.name }),
      let id = timer.values["countdown_id"]?.text.flatMap(UUID.init),
      let away = timer.values["away_since"]?.text.flatMap(DateFormat.instant)
    else { return nil }
    return (id, away)
  }
}

extension Journal {
  /// Takes time out that one device logged up to `away` as a guess, when the user stopped earlier on
  /// another one. `known` is what that one logged, and `change` when the timer was last changed by
  /// hand. Counts as a correction, as the longer version of an entry would win otherwise. What the
  /// user corrected themselves stays. False if nothing changed.
  fileprivate mutating func correct(
    _ guessed: [Entry], endingAt away: Date, with known: [Entry], change: Date
  ) -> Bool {
    // Saved times are rounded to milliseconds.
    func same(_ a: Date?, _ b: Date?) -> Bool {
      guard let a, let b else { return false }
      return abs(a.timeIntervalSince(b)) < 0.01
    }
    // The stretch of work that ended with the guess. Midnight splits it.
    var stretch: [Entry] = []
    var begin = away
    while let part = guessed.first(where: { same($0.end, begin) && $0.seconds > 0.01 }),
      let start = part.start
    {
      stretch.append(part)
      begin = start
    }
    guard let first = stretch.last else { return false }
    // Something else was changed, such as the planned time, and the timer still runs since then.
    if let session, session.id == first.countdownID,
      stretch.contains(where: { same($0.start, session.since) })
    {
      return false
    }
    let ids = Set(stretch.map(\.id))
    let seen = known.filter { ids.contains($0.id) }.compactMap(\.end).max()
    // It can have gone on and stopped again since, so only without an entry the last change counts.
    guard let stop = seen ?? (change > begin ? change : nil), stop < away else { return false }
    let before = log
    log = log.compactMap { entry in
      guard ids.contains(entry.id), !entry.edited, let start = entry.start, let end = entry.end,
        end.timeIntervalSince(stop) > 0.01
      else { return entry }
      let seconds = stop.timeIntervalSince(start)
      guard seconds > 0.01 else { return nil }
      var entry = entry
      (entry.seconds, entry.edited) = (seconds, true)
      return entry
    }
    guard log != before else { return false }
    session?.count(log)
    countLeft()
    return true
  }
  /// Restored tasks can come from reminders that were deleted in Apple Reminders since. They stay
  /// as normal tasks. If the reminder does turn up again, it is linked again.
  fileprivate mutating func unlinkLostReminders(_ ids: Set<UUID>) {
    guard let seen = sync.reminderIDs else { return }
    let known = Set(seen.keys).union(seen.values)
    for i in tasks.indices where ids.contains(tasks[i].id) {
      guard let key = tasks[i].reminderID, !known.contains(key) else { continue }
      tasks[i].reminderID = nil
      tasks[i].listID = nil
    }
  }
}

/// Keeps a readable copy of everything in a folder the user picked. Changes made to those files are
/// not read back.
@Observable final class OpenFolder {
  private(set) var url: URL?
  private(set) var error: String?
  @ObservationIgnored private weak var store: Store?
  @ObservationIgnored private var waiting: Task<Void, Never>?
  @ObservationIgnored private let queue = DispatchQueue(label: "KronPal.OpenFolder")
  private static let key = "open_folder"

  @ObservationIgnored private var name = "KronPal"
  @ObservationIgnored private var written: Journal?
  private static let nameKey = "open_folder_name"
  /// Where the files go, so they never mix with others in the chosen folder.
  var target: URL? { url?.appending(path: name) }

  /// "KronPal", unless something else has that name.
  static func freeName(in folder: URL) -> String {
    var name = "KronPal"
    var n = 2
    while !canAdopt(folder.appending(path: name)) {
      name = "KronPal \(n)"
      n += 1
    }
    return name
  }

  /// A copied kronpal.json alone tells us nothing about the other files beside it.
  nonisolated private static func canAdopt(_ target: URL) -> Bool {
    let disk = FileManager.default
    func linked(_ url: URL) -> Bool {
      (try? disk.destinationOfSymbolicLink(atPath: url.path)) != nil
    }
    guard !linked(target) else { return false }
    guard disk.fileExists(atPath: target.path) else { return true }
    guard let names = try? disk.contentsOfDirectory(atPath: target.path) else { return false }
    if names.allSatisfy({ $0 == ".DS_Store" }) { return true }
    let json = target.appending(path: "kronpal.json")
    guard !linked(json), !linked(target.appending(path: "projects")),
      let data = try? Data(contentsOf: json),
      let file = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      file["format"] as? String == "kronpal",
      let journal = try? Portable.decode(data, DateFormat(.current)),
      let expected = try? OpenFiles(journal: journal, calendar: .current).all()
    else { return false }
    for (name, contents) in expected where name != "kronpal.json" && !name.contains("/") {
      let url = target.appending(path: name)
      guard !linked(url) else { return false }
      guard disk.fileExists(atPath: url.path) else { continue }
      guard let found = try? Data(contentsOf: url) else { return false }
      // The guide says something else in every version, below the same title.
      let title = contents.prefix { $0 != UInt8(ascii: "\n") }
      guard found == contents || name == "README.md" && found.starts(with: title) else { return false }
    }
    return true
  }

  #if os(macOS)
    private static let access: URL.BookmarkCreationOptions = .withSecurityScope
    private static let resolving: URL.BookmarkResolutionOptions = .withSecurityScope
  #else
    private static let access: URL.BookmarkCreationOptions = []
    private static let resolving: URL.BookmarkResolutionOptions = []
  #endif

  func start(_ store: Store) {
    self.store = store
    store.onSave = { [weak self] in self?.changed() }
    do {
      guard let text = try store.database?.deviceSetting(Self.key), let data = Data(base64Encoded: text)
      else { return }
      var isStale = false
      let folder = try URL(
        resolvingBookmarkData: data, options: Self.resolving, bookmarkDataIsStale: &isStale)
      _ = folder.startAccessingSecurityScopedResource()
      name = try store.database?.deviceSetting(Self.nameKey) ?? name
      url = folder
      if isStale { try remember(folder) }
      changed()
    } catch { self.error = "The folder could not be opened. \(error.localizedDescription)" }
  }
  private func remember(_ folder: URL) throws {
    try store?.database?.setDeviceSetting(
      Self.key, folder.bookmarkData(options: Self.access).base64EncodedString())
  }
  func choose(_ folder: URL) {
    stop()
    _ = folder.startAccessingSecurityScopedResource()
    do {
      // Possibly the only copy from another Mac, so it is kept.
      name = Self.freeName(in: folder)
      let old = folder.appending(path: name + "/kronpal.json")
      if FileManager.default.fileExists(atPath: old.path) {
        let time = DateFormat.instant(Date()).prefix(19).replacingOccurrences(of: ":", with: "-")
        try FileManager.default.copyItem(
          at: old,
          to: old.deletingLastPathComponent().appending(path: "kronpal until \(time).json"))
      }
      try remember(folder)
      try store?.database?.setDeviceSetting(Self.nameKey, name)
      url = folder
      written = nil
      finish(always: true)
    } catch {
      folder.stopAccessingSecurityScopedResource()
      self.error = error.localizedDescription
    }
  }
  /// The files stay where they are.
  func stop() {
    waiting?.cancel()
    waiting = nil
    queue.sync {}
    url?.stopAccessingSecurityScopedResource()
    url = nil
    error = nil
    try? store?.database?.setDeviceSetting(Self.key, nil)
  }

  private func changed() {
    guard url != nil else { return }
    waiting?.cancel()
    waiting = Task { [weak self] in
      guard (try? await Task.sleep(for: .seconds(2))) != nil else { return }
      self?.waiting = nil
      self?.write()
    }
  }
  /// Writes what is still waiting, before the app quits.
  func finish(always: Bool = false) {
    let isWaiting = waiting != nil
    waiting?.cancel()
    waiting = nil
    if isWaiting || always { write() }
    if !always { queue.sync {} }
  }
  private func write() {
    guard let store, let target else { return }
    var journal = store.withoutDraft(store.data)
    // None of the files contain these, and the timer changes every minute.
    journal.session = nil
    journal.left = [:]
    journal.events.removeAll { $0.externalID != nil }
    journal.sync = SyncSettings()
    guard journal != written else { return }
    written = journal
    let files = OpenFiles(journal: journal, calendar: store.calendar)
    // Writing years of data takes a moment, and folders in a cloud drive can be slow.
    queue.async { [weak self] in
      var problem: String?
      do { try Self.write(files.all(), to: target) } catch { problem = error.localizedDescription }
      DispatchQueue.main.async { [problem] in
        self?.error = problem
        // Try again with the next change.
        if problem != nil { self?.written = nil }
      }
    }
  }
  nonisolated static func write(_ files: [String: Data], to folder: URL) throws {
    let disk = FileManager.default
    let projects = folder.appending(path: "projects")
    try disk.createDirectory(at: projects, withIntermediateDirectories: true)
    // Files in there that we did not make are left alone.
    let marker = Data("---\nkronpal_id: ".utf8)
    func isForeign(_ path: String) -> Bool {
      let url = folder.appending(path: path)
      guard disk.fileExists(atPath: url.path) else { return false }
      return (try? Data(contentsOf: url))?.starts(with: marker) != true
    }
    let wanted = files
    var files = wanted
    // Most Mac disks do not tell upper from lower case.
    var used = Set(wanted.keys.map { $0.lowercased() })
    for path in wanted.keys.sorted() where path.hasPrefix("projects/") && isForeign(path) {
      var name = path
      var n = 1
      while used.contains(name.lowercased()) || isForeign(name) {
        name = path.dropLast(3) + (n == 1 ? " (KronPal).md" : " (KronPal \(n)).md")
        n += 1
      }
      used.insert(name.lowercased())
      files[name] = files.removeValue(forKey: path)
    }
    // Outlines of projects that were renamed or deleted.
    for url in try disk.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)
    where url.pathExtension == "md" && files["projects/" + url.lastPathComponent] == nil {
      if try Data(contentsOf: url).starts(with: marker) { try disk.removeItem(at: url) }
    }
    for (path, data) in files {
      let url = folder.appending(path: path)
      if (try? Data(contentsOf: url)) != data { try data.write(to: url, options: .atomic) }
    }
  }
}
