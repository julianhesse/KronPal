import SwiftUI
import UserNotifications
import WatchKit

@main struct WatchApp: App {
  @Environment(\.scenePhase) private var phase
  private let host = MobileHost.shared
  var body: some Scene {
    WindowGroup {
      Group {
        if host.store.isBroken { WatchStorageProblem() } else { WatchHome() }
      }.environment(host.store).tint(KP.focus)
    }.onChange(of: phase, initial: true) {
      switch phase {
      case .active: host.begin()
      case .background: host.end()
      default: break
      }
    }
    WKNotificationScene(
      controller: TimeUpNotification.self, category: NoticeKind.timeUp.rawValue)
    WKNotificationScene(controller: LeaveNotification.self, category: NoticeKind.leave.rawValue)
  }
}

/// What can be opened from the first screen.
enum WatchPlace: Hashable { case controls, options(UUID), choose, list(FocusPlace) }
/// Something to fill in.
enum WatchSheet: Identifiable {
  case edit(WorkItem)
  case add(next: UUID?, edge: VerticalEdge)
  var id: String {
    switch self {
    case .edit(let task): task.id.uuidString
    case .add(let task, let edge): "add\(edge.rawValue)" + (task?.uuidString ?? "")
    }
  }
}
@Observable final class WatchRouter {
  var path: [WatchPlace] = []
  var sheet: WatchSheet?
  /// A task that was just deleted, as long as that can be undone here.
  var deleted: (name: String, step: UUID)?
}

/// Timer, next event and today in one scroll.
struct WatchHome: View {
  @Environment(Store.self) private var store
  @Environment(\.isLuminanceReduced) private var isDimmed
  @State private var router = WatchRouter()

  var body: some View {
    @Bindable var router = router
    NavigationStack(path: $router.path) {
      Group {
        if isDimmed, store.current != nil {
          WristDown()
        } else {
          GeometryReader { screen in
            ScrollView {
              VStack(spacing: 6) {
                WatchSaveProblem()
                top(screen.size)
                if let (event, _) = store.nextEvent { WatchEventRow(event: event) }
                WatchToday()
              }.padding(.horizontal, 2).padding(.bottom, 12)
            }
          }
        }
      }
      .overlay(alignment: .bottom) {
        UndoDelete().animation(KP.motion(.smooth(duration: 0.3)), value: router.deleted?.step)
      }
      .toolbar {
        if !isDimmed {
          ToolbarItem(placement: .topBarLeading) {
            Button("New task", systemImage: "plus") {
              router.sheet = .add(next: nil, edge: .bottom)
            }.foregroundStyle(.white).tint(nil)
          }
        }
      }
      .navigationDestination(for: WatchPlace.self) { place in
        switch place {
        case .controls: WatchControls()
        case .options(let id): TaskOptions(id: id)
        case .choose: ChooseFocus()
        case .list(let place): FocusTasks(place: place)
        }
      }
    }
    .environment(router)
    .sheet(item: $router.sheet) { sheet in
      Group {
        switch sheet {
        case .edit(let task): EditTask(task, store: store)
        case .add(let task, let edge): AddTask(next: task, edge: edge)
        }
      }.environment(store).tint(KP.focus)
    }
    .fullScreenCover(
      isPresented: Binding { store.alarm != nil } set: { if !$0 { store.dismissAlarm() } }
    ) {
      WatchAlarm().environment(store).tint(KP.control)
    }
    .modifier(WatchQuestions())
    .onOpenURL { url in
      router.sheet = nil
      router.path = []
      if PlanLink(url) == .newTask { router.sheet = .add(next: nil, edge: .bottom) }
    }
    .onChange(of: store.current?.id) {
      if router.path != [] { router.path = [] }
    }
    .onChange(of: router.deleted?.step) { _, step in
      guard step != nil else { return }
      Task {
        try? await Task.sleep(for: .seconds(8))
        if router.deleted?.step == step { router.deleted = nil }
      }
    }
  }

  @ViewBuilder private func top(_ screen: CGSize) -> some View {
    if let task = store.current {
      if store.remaining < 0 {
        Overtime(task: task).frame(minHeight: screen.height)
      } else {
        // The next event looks out from below. It moves up when it is time to leave soon.
        let soon = store.leavingSoon != nil
        let peek: CGFloat = soon ? 34 : 4
        let size = min(screen.width * 0.66, screen.height - peek - (store.running ? 30 : 48))
        WatchTimer(size: size)
      }
    } else {
      WatchIdle().frame(minHeight: screen.height - 8)
    }
  }
}

// MARK: Focus

/// The time left as a slice. One turn is an hour, like on a kitchen timer.
struct WatchTimer: View {
  @Environment(Store.self) private var store
  @Environment(WatchRouter.self) private var router
  let size: CGFloat
  var body: some View {
    let color = store.running ? KP.focus : KP.warning
    VStack(spacing: 2) {
      ZStack {
        ForEach(0..<12, id: \.self) { i in
          Capsule().fill(.white.opacity(0.7)).frame(width: 1.5, height: size * 0.045)
            .offset(y: -size * 0.475).rotationEffect(.degrees(Double(i) * 30))
        }
        Circle().fill(KP.raised).padding(size * 0.075)
        Slice(part: min(1, store.remaining / 3600)).fill(color).padding(size * 0.075)
          .animation(KP.motion(.smooth(duration: 0.4)), value: store.planned)
        Button {
          store.toggleTimer()
        } label: {
          Image(systemName: store.running ? "pause.fill" : "play.fill")
            .font(.system(size: size * 0.13)).foregroundStyle(.black)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: size * 0.3, height: size * 0.3).background(.white, in: Circle())
            // Easier to hit than what is drawn.
            .padding(size * 0.1).contentShape(Circle())
        }.buttonStyle(PressStyle()).accessibilityLabel(store.running ? "Pause" : "Resume")
      }.frame(width: size, height: size)
      Button {
        router.path = [.controls]
      } label: {
        VStack(spacing: 0) {
          Text(store.timerText).font(.system(size: 18, weight: .medium)).monospacedDigit()
          if !store.running { Text("Paused").font(.system(size: 15, weight: .semibold)) }
        }.foregroundStyle(store.running ? .white : KP.warning)
          .frame(maxWidth: .infinity).contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityHint("Shows the controls of the timer")
    }
  }
}
private struct Slice: Shape {
  var part: Double
  var animatableData: Double {
    get { part }
    set { part = newValue }
  }
  func path(in rect: CGRect) -> Path {
    let center = CGPoint(x: rect.midX, y: rect.midY)
    guard part < 1 else { return Path(ellipseIn: rect) }
    guard part > 0 else { return Path() }
    return Path { path in
      path.move(to: center)
      path.addArc(
        center: center, radius: rect.width / 2, startAngle: .degrees(-90),
        endAngle: .degrees(-90 - part * 360), clockwise: true)
      path.closeSubpath()
    }
  }
}

/// The time with everything that changes it.
struct WatchControls: View {
  @Environment(Store.self) private var store
  /// How far the crown was turned. Only the difference counts.
  @State private var turned = 0.0
  @FocusState private var focused: Bool
  var body: some View {
    if let task = store.current {
      if store.remaining < 0 {
        Overtime(task: task)
      } else {
        VStack(spacing: 6) {
          TimeLeft(task: task)
          Spacer(minLength: 0)
          HStack(spacing: 6) {
            WatchButton(title: "-5m", label: "Remove 5 minutes") { store.adjust(-5) }
            WatchButton(title: "+5m", label: "Add 5 minutes") { store.adjust(5) }
          }
          HStack(spacing: 6) {
            TextFieldLink(prompt: Text("Write down a thought")) {
              WatchLabel(title: "Note", icon: "pencil")
            } onSubmit: {
              let text = $0.trimmingCharacters(in: .whitespacesAndNewlines)
              if !text.isEmpty { store.addNote(text) }
            }.buttonStyle(PressStyle())
            WatchButton(title: "Done", icon: "checkmark", fill: KP.focusTint, ink: KP.focus) {
              store.complete()
            }
          }
        }.padding(.horizontal, 4).padding(.bottom, 8).ignoresSafeArea(edges: .bottom)
          .focusable().focused($focused).focusEffectDisabled()
          .digitalCrownRotation(
            $turned, from: -1000, through: 1000, by: 1, sensitivity: .low, isContinuous: true,
            isHapticFeedbackEnabled: true
          )
          .onChange(of: turned.rounded()) { old, new in
            // It starts over at the other end.
            if abs(new - old) < 500 { store.adjust(Int(new - old)) }
          }
          .onAppear { focused = true }
      }
    }
  }
}

private struct TimeLeft: View {
  @Environment(Store.self) private var store
  let task: WorkItem
  var body: some View {
    VStack(spacing: 0) {
      Text(task.title).font(.system(size: 15)).lineLimit(1).foregroundStyle(store.color(task).ink)
      Text(store.timerText).font(.system(size: WatchSize.isSmall ? 36 : 42, weight: .bold)).monospacedDigit().lineLimit(1)
        .minimumScaleFactor(0.5).contentTransition(.numericText())
        .foregroundStyle(store.running ? .white : KP.warning)
        .animation(KP.motion(.snappy(duration: 0.3)), value: store.planned)
        .fixedSize(horizontal: false, vertical: true)
      Text(store.focusCaption).font(.system(size: 14))
        .foregroundStyle(store.running ? KP.secondary : KP.warning)
    }.accessibilityElement(children: .combine)
  }
}

private struct Overtime: View {
  @Environment(Store.self) private var store
  let task: WorkItem
  var body: some View {
    VStack(spacing: 6) {
      TimeLeft(task: task)
      Spacer(minLength: 0)
      WatchButton(title: "+5m", label: "Add 5 minutes") { store.extendFocus(5) }
      WatchButton(title: "Done", icon: "checkmark", fill: KP.focusTint, ink: KP.focus) {
        store.complete()
      }
    }.padding(.horizontal, 4).padding(.top, 10)
  }
}

/// Nothing is running: what was done and what could come next.
private struct WatchIdle: View {
  @Environment(Store.self) private var store
  @Environment(WatchRouter.self) private var router
  var body: some View {
    let item = store.nextItems.first { store.taskToStart($0) != nil }
    let task = store.taskToStart(item)
    VStack(spacing: 6) {
      if let done = store.lastCompleted {
        let size: CGFloat = WatchSize.isSmall ? 42 : 56
        Image(systemName: "checkmark").font(.system(size: size * 0.43, weight: .medium))
          .foregroundStyle(.black).frame(width: size, height: size).background(KP.focus, in: Circle())
          .popIn(KP.focus)
        Text("Completed").font(.system(size: 20, weight: .semibold))
        Text(done.title).font(.system(size: 14)).foregroundStyle(KP.secondary).lineLimit(1)
        Spacer(minLength: 0)
        if let task {
          Text("Next: " + task.title).font(.system(size: 14)).lineLimit(1)
            .foregroundStyle(store.color(task).ink)
          WatchButton(title: "Start", icon: "play.fill", fill: KP.focus, ink: .black) {
            store.start(task)
          }
        } else {
          choose("Choose a task")
        }
      } else if let item, let task {
        Spacer(minLength: 0)
        Text(item.start > store.now ? "Next at " + KP.time(item.start) : "Planned for now")
          .font(.system(size: 15)).foregroundStyle(KP.secondary)
        Text(task.title).font(.system(size: 18, weight: .medium)).lineLimit(2)
          .foregroundStyle(store.color(task).ink).multilineTextAlignment(.center)
        Text(KP.duration(task.minutes) + " planned").font(.system(size: 15))
          .foregroundStyle(KP.secondary)
        Spacer(minLength: 0)
        WatchButton(title: "Start focus", icon: "play.fill", fill: KP.focus, ink: .black, height: 50) {
          store.start(task)
        }
        choose("Choose another")
      } else {
        Spacer(minLength: 0)
        Text("Nothing else scheduled").font(.system(size: 16)).foregroundStyle(KP.secondary)
          .multilineTextAlignment(.center)
        Spacer(minLength: 0)
        choose("Choose a task")
      }
    }.frame(maxWidth: .infinity).padding(.horizontal, 4)
  }
  private func choose(_ title: String) -> some View {
    WatchButton(title: title) { router.path = [.choose] }
  }
}

/// What stays visible while the wrist is down. It changes once a minute.
private struct WristDown: View {
  @Environment(Store.self) private var store
  var body: some View {
    if let task = store.current {
      TimelineView(.everyMinute) { context in
        // The store may stand still meanwhile.
        let ahead = store.clock.read().timeIntervalSinceNow
        let date = context.date.addingTimeInterval(ahead)
        let left = store.timerEnd.map { $0.timeIntervalSince(date) } ?? store.remaining
        let color = store.running ? KP.focus : KP.warning
        VStack(spacing: 4) {
          ZStack {
            Circle().stroke(KP.control, lineWidth: 3)
            Circle().trim(from: 0, to: min(1, max(0, left / max(1, store.planned))))
              .stroke(color.opacity(0.6), lineWidth: 3).rotationEffect(.degrees(-90))
            Text((left < 0 ? "+" : "") + "\(Int(ceil(abs(left) / 60)))")
              .font(.system(size: 36, weight: .medium)).foregroundStyle(KP.secondary)
          }.padding(4).frame(maxWidth: 124, maxHeight: 124).padding(.bottom, 8)
          Text(task.title).font(.system(size: 15)).lineLimit(1)
            .foregroundStyle(store.color(task).ink.opacity(0.7))
          Text(store.running ? left < 0 ? "Overtime" : store.focusCaption : "Paused")
            .font(.system(size: 14)).foregroundStyle(KP.secondary)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }
}

/// A task is due or the time is over.
private struct WatchAlarm: View {
  @Environment(Store.self) private var store
  var body: some View {
    let isStart = store.alarm?.isStart == true
    VStack(spacing: 6) {
      NoticeHead(
        icon: "timer", tone: Tone(ink: KP.focus, tint: KP.focusTint), title: store.alarmTitle,
        name: store.alarmName ?? "",
        ink: isStart ? store.alarmColor : store.current.map { store.color($0).ink } ?? .white)
      Spacer(minLength: 0)
      HStack(spacing: 6) {
        if !isStart { WatchButton(title: "+5m", label: "Add 5 minutes") { store.extendFocus(5) } }
        WatchButton(title: "Snooze") { store.snoozeAlarm() }
      }
      if isStart {
        WatchButton(title: "Start", icon: "play.fill", fill: KP.focus, ink: .black) {
          store.startAlarm()
        }
      } else {
        WatchButton(title: "Done", icon: "checkmark", fill: KP.focus, ink: .black) {
          store.complete()
        }
      }
    }.padding(.horizontal, 4)
  }
}

private struct WatchQuestions: ViewModifier {
  @Environment(Store.self) private var store
  func body(content: Content) -> some View {
    content
      .alert(
        "Were you still working?",
        isPresented: Binding(get: { store.awaySince != nil }, set: { _ in }),
        presenting: store.awaySince
      ) { start in
        Button("Yes, count \(KP.duration(Int(store.now.timeIntervalSince(start) / 60)))") {
          store.resolveAway(worked: true)
        }
        Button("No, leave it out", role: .cancel) { store.resolveAway(worked: false) }
      } message: { start in
        Text("KronPal was closed since \(store.sessionLabel(start)).")
      }
      .alert(
        "Something went wrong",
        isPresented: Binding(
          get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })
      ) {
        Button("OK") { store.errorMessage = nil }
      } message: {
        Text(store.errorMessage ?? "")
      }
  }
}

/// Takes the place of the app when the saved plan could not be opened. Anything entered now would be
/// lost.
private struct WatchStorageProblem: View {
  @Environment(Store.self) private var store
  @State private var asking = false
  @State private var error: String?
  var body: some View {
    ScrollView {
      VStack(spacing: 8) {
        Text("Your plan could not be opened").font(.system(size: 17, weight: .semibold))
          .multilineTextAlignment(.center)
        Text(error ?? store.storageError ?? "").font(.system(size: 14))
          .foregroundStyle(KP.secondary)
        WatchButton(title: "Try again") { MobileHost.shared.reopen() }
        WatchButton(title: "Get it from iPhone") { asking = true }
      }.padding(.horizontal, 4)
    }.confirmationDialog("Get the plan from your iPhone?", isPresented: $asking) {
      Button("Get from iPhone", role: .destructive) {
        do { try MobileHost.shared.startOver() } catch { self.error = error.localizedDescription }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Changes that are only on this watch will not be shown. Their file is kept.")
    }
  }
}
/// The last changes are only in memory.
private struct WatchSaveProblem: View {
  @Environment(Store.self) private var store
  var body: some View {
    if store.isSaved, let problem = store.storageError {
      VStack(alignment: .leading, spacing: 6) {
        Text("Not saved").font(.system(size: 16, weight: .semibold)).foregroundStyle(KP.urgent)
        Text(problem).font(.system(size: 14)).foregroundStyle(KP.secondary)
        WatchButton(title: "Try again", fill: KP.control) { store.save() }
      }.padding(10).background(KP.raised, in: RoundedRectangle(cornerRadius: 14))
    }
  }
}

// MARK: Parts

enum WatchSize {
  /// The small watches have no room for the full size of everything.
  static let isSmall = WKInterfaceDevice.current().screenBounds.height < 235
  static let button: CGFloat = isSmall ? 34 : 40
}

struct WatchLabel: View {
  var title: String
  var icon: String?
  var fill: Color = KP.raised
  var ink: Color = .white
  var height: CGFloat = WatchSize.button
  var body: some View {
    HStack(spacing: 6) {
      if let icon { Image(systemName: icon).font(.system(size: 14, weight: .semibold)) }
      Text(title).lineLimit(1).minimumScaleFactor(0.7)
    }.font(.system(size: 16, weight: .medium)).foregroundStyle(ink).padding(.horizontal, 10)
      .frame(maxWidth: .infinity).frame(height: height).background(fill, in: Capsule())
      .contentShape(Capsule())
  }
}
struct WatchButton: View {
  var title: String
  var icon: String?
  var fill: Color = KP.raised
  var ink: Color = .white
  var height: CGFloat = WatchSize.button
  /// For VoiceOver, where the title is short.
  var label: String?
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      WatchLabel(title: title, icon: icon, fill: fill, ink: ink, height: height)
    }.buttonStyle(PressStyle()).accessibilityLabel(label ?? title)
  }
}

/// The top of an alarm or a notification.
struct NoticeHead: View {
  let icon: String
  let tone: Tone
  let title: String
  let name: String
  let ink: Color
  var detail: String?
  var body: some View {
    VStack(spacing: 2) {
      Image(systemName: icon).font(.system(size: 20, weight: .medium)).foregroundStyle(tone.ink)
        .frame(width: 42, height: 42).background(tone.tint, in: Circle()).padding(.bottom, 6)
        .accessibilityHidden(true)
      Text(title).font(.system(size: 19, weight: .semibold))
      Text(name).font(.system(size: 15)).foregroundStyle(ink).lineLimit(2)
        .multilineTextAlignment(.center)
      if let detail { Text(detail).font(.system(size: 14)).foregroundStyle(KP.secondary) }
    }.frame(maxWidth: .infinity)
  }
}

// MARK: Notifications

final class TimeUpNotification: WKUserNotificationHostingController<NoticeHead> {
  private var name = ""
  override func didReceive(_ notification: UNNotification) {
    name = notification.request.content.body
  }
  override var body: NoticeHead {
    let store = MobileHost.shared.store
    return NoticeHead(
      icon: "timer", tone: Tone(ink: KP.focus, tint: KP.focusTint), title: "Time is up", name: name,
      ink: store.current.map { store.color($0).ink } ?? .white)
  }
}
final class LeaveNotification: WKUserNotificationHostingController<NoticeHead> {
  private var content: UNNotificationContent?
  private var id = ""
  override func didReceive(_ notification: UNNotification) {
    (content, id) = (notification.request.content, notification.request.identifier)
  }
  override var body: NoticeHead {
    let store = MobileHost.shared.store
    let event = store.data.events.first { "leave:" + $0.id.uuidString == id }
    let tone = event.map { store.color($0) } ?? Hue.purple.tone
    // Without the event, such as right after the first start, the text of the iPhone has it all.
    return NoticeHead(
      icon: "calendar", tone: tone, title: "Time to leave",
      name: event?.title ?? content?.body ?? "", ink: tone.ink,
      detail: event.map { KP.time($0.start) + "–" + KP.time($0.end) })
  }
}
