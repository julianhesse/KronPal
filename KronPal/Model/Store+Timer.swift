import Foundation

extension Store {
  var current: WorkItem? { task(data.session?.taskID) }
  var running: Bool { data.session?.since != nil }
  var live: Double { data.session?.since.map { max(0, now.timeIntervalSince($0)) } ?? 0 }
  var elapsed: Double {
    guard let session = data.session else { return 0 }
    // Another device may have logged a part of the running time already, which is counted then.
    return session.elapsed
      + (session.id == nil ? live : liveEntries.reduce(0) { $0 + $1.seconds })
  }
  var planned: Double { data.session?.planned ?? 0 }
  var remaining: Double { planned - elapsed }
  var fraction: Double { planned > 0 ? max(0, remaining / planned) : 0 }
  var timerText: String {
    let n = Int(ceil(abs(remaining)))
    return (remaining < 0 ? "+" : "") + String(format: "%02d:%02d", n / 60, n % 60)
  }
  func start(_ item: WorkItem) {
    guard let item = task(item.id), !item.done, !data.archive.contains(item) else { return }
    choosing = false
    if focusPlace?.covers(item) != true { focusPlace = place(of: item) }
    if current?.id == item.id {
      resume()
      return
    }
    savingTogether {
      checkpoint()
      lastCompleted = nil
      finishedTimers[item.id] = nil
      var next = data
      next.left = next.left.filter { task($0.key)?.done == false }
      if let current, let session = next.session {
        let timer = LeftTimer(
          planned: session.planned, elapsed: session.elapsed, estimate: current.estimate,
          id: session.id)
        next.left[current.id] = timer.isWorthKeeping ? timer : nil
      }
      var session = Session(
        taskID: item.id, planned: Double(item.estimate) * 60, since: now, seen: now,
        device: database?.device)
      if let timer = next.left.removeValue(forKey: item.id) {
        session.planned = max(0, timer.planned + Double(item.estimate - timer.estimate) * 60)
        session.elapsed = timer.elapsed
        session.id = timer.id
      }
      next.session = session
      data = next
      update(item.id) { $0.touched = now }
    }
    // An answer to the last time it was over says nothing about this time.
    alarmMemory.silent = alarmMemory.silent.filter { $0.key.taskID != item.id || $0.key.isStart }
    // Going on with one whose time is over is an answer already.
    settleTimeUp()
  }
  /// Moves the time since then into the log, unless it was already deleted on another device.
  func log(_ session: inout Session, in journal: inout Journal, until limit: Date? = nil) {
    let new = entries(until: limit)
    journal.add(new.filter { database?.isDeleted($0) != true })
    session.elapsed += new.reduce(0) { $0 + $1.seconds }
    session.count(journal.log)
  }
  /// The time since the timer was started or last saved, split by day.
  func entries(until limit: Date? = nil) -> [Entry] {
    guard let s = data.session, let since = s.since else { return [] }
    func id(_ start: Date) -> UUID {
      // Two devices that log the same stretch create the same entry, so it counts once.
      UUID(stable: "time:\(s.taskID.uuidString):\(DateFormat.milliseconds(start))")
    }
    // Entries from another device can arrive before its timer. Then the last one goes on.
    let first = calendar.startOfDay(for: since)
    let logged = timeLog.days.prefix { $0.day >= first }.flatMap(\.slices).map(\.entry).filter {
      guard let start = $0.start, start > since, let countdown = s.id else { return false }
      return $0.countdownID == countdown && $0.taskID == s.taskID && $0.id == id(start)
    }
    var cursor = logged.compactMap(\.start).max() ?? since
    let limit = limit ?? now
    var result: [Entry] = []
    while cursor < limit {
      let end = min(day(1, from: cursor), limit)
      result.append(
        Entry(
          id: id(cursor),
          taskID: s.taskID, day: calendar.startOfDay(for: cursor),
          seconds: end.timeIntervalSince(cursor), start: cursor, countdownID: s.id))
      cursor = end
    }
    return result
  }
  func checkpoint(pause: Bool = false) {
    tick()
    guard var s = data.session, let since = s.since else { return }
    var next = data
    log(&s, in: &next)
    s.since = pause ? nil : max(since, now)
    s.seen = now
    next.session = s
    data = next
  }
  /// Ends the timer because its task is done. Reopening the task brings it back.
  func finishSession() {
    checkpoint()
    if let session = data.session {
      finishedTimers[session.taskID] = FinishedTimer(session: session, date: now)
    }
    data.session = nil
  }
  /// Tasks can also be reopened elsewhere, or by a new day. Their old timers are over then.
  func forgetReopenedTimers() {
    finishedTimers = finishedTimers.filter { task($0.key).map(ticked) == true }
  }
  /// Brings the timers of these tasks back if they are open again. The time in between does not
  /// count. While another timer is there, theirs waits until the task is started.
  func reopenTimers(_ ids: Set<UUID>) {
    for id in ids {
      guard let timer = finishedTimers[id], let item = task(id), !ticked(item),
        !data.archive.contains(item)
      else { continue }
      finishedTimers[id] = nil
      guard current?.id != id else { continue }
      var session = timer.session
      session.count(data.log)
      if current != nil {
        data.left[id] = LeftTimer(
          planned: session.planned, elapsed: session.elapsed, estimate: item.estimate,
          id: session.id)
        continue
      }
      tick()
      // Later on, the user is hardly still working on it.
      let goesOn = session.since != nil && now.timeIntervalSince(timer.date) < 300
      session.since = goesOn ? now : nil
      session.seen = now
      session.awaySince = nil
      session.device = database?.device
      data.session = session
      settleTimeUp()
    }
  }
  func pause() {
    checkpoint(pause: true)
    settleAlarm()
  }
  func resume() {
    tick()
    guard !running, var s = data.session else { return }
    s.since = now
    s.seen = now
    s.awaySince = nil
    s.device = database?.device
    data.session = s
  }
  /// Saves what is still being typed and the time so far. A timer from another device keeps running
  /// there.
  @discardableResult func quit() -> Bool {
    finishEditing()
    if ownsTimer { checkpoint() }
    return !isUnsaved || save()
  }
  func toggleTimer() { if running { pause() } else { resume() } }
  func adjust(_ minutes: Int) {
    tick()
    let delta = Double(minutes) * 60
    let change = max(-max(0, remaining), delta)
    data.session?.planned += change
    settleTimeUp()
  }
  func invested(_ id: UUID, on date: Date? = nil) -> Double {
    let day = date.map { calendar.startOfDay(for: $0) }
    let days = timeLog.totals[id]
    let saved = day.map { days?[$0] ?? 0 } ?? days?.values.reduce(0, +) ?? 0
    guard data.session?.taskID == id else { return saved }
    return liveSlices.filter { day == nil || $0.day == day }.reduce(saved) { $0 + $1.seconds }
  }
  func complete() { if let current { toggleDone(current) } }
  var focusCaption: String {
    guard running else { return "Paused" }
    if remaining < 0 { return "Overtime" }
    return "until " + KP.time(now.addingTimeInterval(remaining))
  }
}
