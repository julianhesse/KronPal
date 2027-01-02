import AppIntents
import Foundation

/// What buttons outside of the app can do. They can be out of date by the time they are pressed, so
/// they say what they were about.
nonisolated enum PlanAction: Codable, Equatable {
  /// Pauses or resumes, or does just one of them.
  case toggleTimer(_ timer: UUID? = nil, pause: Bool? = nil)
  /// On the way to an event, which needs no more reminding.
  case pause(_ timer: UUID? = nil, leave: UUID? = nil)
  case finish(_ timer: UUID? = nil)
  case dismissLeave(_ event: UUID? = nil)
  case adjust(Int, _ timer: UUID? = nil)
  /// With whether it was done where the button is.
  case toggleTask(UUID, done: Bool? = nil)
  case start(UUID)
}

extension Store {
  /// Tells this countdown from all others.
  var timerID: UUID? { data.session.map { $0.id ?? $0.taskID } }
  /// Nothing in particular means the one that is there now.
  func isCurrent(_ timer: UUID?) -> Bool { timer == nil || timer == timerID }

  func perform(_ action: PlanAction) {
    tick()
    switch action {
    case .toggleTimer(let timer, let pause):
      if isCurrent(timer), pause == nil || pause == running { toggleTimer() }
    case .pause(let timer, _): if isCurrent(timer), running { self.pause() }
    case .finish(let timer): if isCurrent(timer) { complete() }
    case .adjust(let minutes, let timer):
      guard isCurrent(timer) else { return }
      // When the time is over, more of it counts from now.
      if remaining < 0, minutes > 0 { extendFocus(minutes) } else { adjust(minutes) }
    case .toggleTask(let id, let done):
      if let task = task(id), done == nil || done == ticked(task) { toggleDone(task) }
    case .start(let id): if let task = task(id) { start(task) }
    case .dismissLeave: break
    }
  }
}

/// Hands an action to the app. Buttons in widgets and Live Activities run in the app's process, which
/// the system starts in the background if needed.
enum PlanBridge {
  static var handler: ((PlanAction) -> Void)?
  /// Actions from before the app was ready.
  private(set) static var waiting: [PlanAction] = []
  static func run(_ action: PlanAction) {
    if let handler { handler(action) } else { waiting.append(action) }
  }
  static func connect(_ handler: @escaping (PlanAction) -> Void) {
    self.handler = handler
    let actions = waiting
    waiting = []
    actions.forEach(handler)
  }
}

#if os(iOS)
  /// Makes the system run it in the app instead of the widget.
  typealias AppProcessIntent = LiveActivityIntent
#else
  typealias AppProcessIntent = AppIntent
#endif

struct ToggleTimerIntent: AppProcessIntent {
  static let title: LocalizedStringResource = "Pause or Resume Timer"
  #if os(watchOS)
    static let openAppWhenRun = true
  #endif
  /// Nil for the timer that is there, whichever it is.
  @Parameter(title: "Timer") var timer: String?
  @Parameter(title: "Only Pause") var pause: Bool?
  init() {}
  /// The button of a widget, which shows either pause or play.
  init(_ timer: UUID?, pause: Bool) {
    self.timer = timer?.uuidString
    self.pause = pause
  }
  func perform() async throws -> some IntentResult {
    let (timer, pause) = (timer.flatMap(UUID.init), pause)
    await MainActor.run { PlanBridge.run(.toggleTimer(timer, pause: pause)) }
    return .result()
  }
}

struct AdjustTimerIntent: AppProcessIntent {
  static let title: LocalizedStringResource = "Change Timer"
  #if os(watchOS)
    static let openAppWhenRun = true
  #endif
  @Parameter(title: "Minutes") var minutes: Int
  init() { minutes = 5 }
  @Parameter(title: "Timer") var timer: String?
  init(_ minutes: Int, _ timer: UUID?) {
    self.minutes = minutes
    self.timer = timer?.uuidString
  }
  func perform() async throws -> some IntentResult {
    let (minutes, timer) = (minutes, timer.flatMap(UUID.init))
    await MainActor.run { PlanBridge.run(.adjust(minutes, timer)) }
    return .result()
  }
}

struct FinishFocusIntent: AppProcessIntent {
  static let title: LocalizedStringResource = "Complete Task in Focus"
  #if os(watchOS)
    static let openAppWhenRun = true
  #endif
  @Parameter(title: "Timer") var timer: String?
  init() {}
  init(_ timer: UUID?) { self.timer = timer?.uuidString }
  func perform() async throws -> some IntentResult {
    let timer = timer.flatMap(UUID.init)
    await MainActor.run { PlanBridge.run(.finish(timer)) }
    return .result()
  }
}

struct ToggleTaskIntent: AppProcessIntent {
  static let title: LocalizedStringResource = "Complete Task"
  static let isDiscoverable = false
  #if os(watchOS)
    static let openAppWhenRun = true
  #endif
  @Parameter(title: "Task") var task: String
  @Parameter(title: "Done") var done: Bool
  init() { (task, done) = ("", false) }
  init(_ id: UUID, done: Bool) { (task, self.done) = (id.uuidString, done) }
  func perform() async throws -> some IntentResult {
    if let id = UUID(uuidString: task) {
      let done = done
      await MainActor.run { PlanBridge.run(.toggleTask(id, done: done)) }
    }
    return .result()
  }
}

struct StartTaskIntent: AppProcessIntent {
  static let title: LocalizedStringResource = "Start Task"
  static let isDiscoverable = false
  #if os(watchOS)
    static let openAppWhenRun = true
  #endif
  @Parameter(title: "Task") var task: String
  init() { task = "" }
  init(_ id: UUID) { task = id.uuidString }
  func perform() async throws -> some IntentResult {
    if let id = UUID(uuidString: task) { await MainActor.run { PlanBridge.run(.start(id)) } }
    return .result()
  }
}

/// The timer stands still on the way to an event.
struct PauseForLeaveIntent: AppProcessIntent {
  static let title: LocalizedStringResource = "Pause Timer"
  static let isDiscoverable = false
  @Parameter(title: "Timer") var timer: String?
  @Parameter(title: "Event") var event: String?
  init() {}
  init(_ timer: UUID?, _ event: UUID?) {
    self.timer = timer?.uuidString
    self.event = event?.uuidString
  }
  func perform() async throws -> some IntentResult {
    let (timer, event) = (timer.flatMap(UUID.init), event.flatMap(UUID.init))
    await MainActor.run { PlanBridge.run(.pause(timer, leave: event)) }
    return .result()
  }
}

/// Goes back to the timer after "Time to leave" was shown.
struct DismissLeaveIntent: AppProcessIntent {
  static let title: LocalizedStringResource = "Dismiss Time to Leave"
  static let isDiscoverable = false
  @Parameter(title: "Event") var event: String?
  init() {}
  init(_ event: UUID?) { self.event = event?.uuidString }
  func perform() async throws -> some IntentResult {
    let event = event.flatMap(UUID.init)
    await MainActor.run { PlanBridge.run(.dismissLeave(event)) }
    return .result()
  }
}

/// Places in the app that widgets open.
nonisolated enum PlanLink: String {
  case overview, focus, projects
  case newTask = "new-task"
  case note
  var url: URL { URL(string: "kronpal://" + rawValue)! }
  init?(_ url: URL) {
    guard url.scheme == "kronpal", let link = url.host().flatMap(PlanLink.init(rawValue:)) else {
      return nil
    }
    self = link
  }
}
