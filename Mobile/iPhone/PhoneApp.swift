import SwiftUI

@main struct PhoneApp: App {
  @Environment(\.scenePhase) private var phase
  private let host = MobileHost.shared
  var body: some Scene {
    WindowGroup {
      Group {
        if host.store.isBroken { PhoneStorageProblem() } else { PhoneTabs() }
      }.environment(host.store).preferredColorScheme(.dark).tint(KP.focus)
    }.onChange(of: phase, initial: true) {
      switch phase {
      case .active: host.begin()
      case .background: host.end()
      default: break
      }
    }
  }
}

/// Something on top of the current screen.
enum PhoneSheet: Identifiable {
  case task(WorkItem), event(Appointment), note, settings
  case new(NewTask)
  case project(Project?)
  var id: String {
    switch self {
    case .task(let task): task.id.uuidString
    case .event(let event): event.id.uuidString
    case .note: "note"
    case .settings: "settings"
    case .new: "new"
    case .project(let project): "project" + (project?.id.uuidString ?? "")
    }
  }
}
/// Where a new task starts out.
struct NewTask {
  var projectID: UUID?
  var groupID: UUID?
  var start: Date?
}
/// Opens sheets from anywhere.
@Observable final class PhoneRouter {
  var sheet: PhoneSheet?
  var path: [PhonePlace] = []
}
enum PhonePlace: Hashable { case inbox, archive, project(UUID) }

struct PhoneTabs: View {
  enum Page: Hashable { case overview, focus, projects }
  @Environment(Store.self) private var store
  @State private var router = PhoneRouter()

  /// The screens of the Mac app, as the store also opens them.
  private var page: Binding<Page> {
    Binding {
      switch store.screen {
      case .overview: .overview
      case .focus: .focus
      case .inbox, .search, .project: .projects
      }
    } set: { page in
      switch page {
      case .overview: store.screen = .overview
      case .focus: store.screen = .focus
      case .projects:
        // Tapping the tab again goes back to all projects.
        if case .projects = self.page.wrappedValue { router.path = [] }
        store.screen = .search
      }
    }
  }

  var body: some View {
    @Bindable var router = router
    TabView(selection: page) {
      Tab("Overview", systemImage: "calendar", value: .overview) { PhoneOverview() }
      Tab("Focus", systemImage: "timer", value: .focus) { PhoneFocus() }
      Tab("Projects", systemImage: "checklist", value: .projects) { PhoneProjects() }
    }
    .tabViewBottomAccessory(isEnabled: store.current != nil && store.screen != .focus) {
      TimerBar()
    }
    .environment(router)
    .overlay { CelebrationOverlay() }
    .overlay(alignment: .top) {
      VStack(spacing: 8) {
        PhoneSaveProblem()
        PhoneAlarm().animation(KP.motion(.spring(duration: 0.4, bounce: 0.2)), value: store.alarm)
      }.padding(.horizontal, 12)
    }
    .sheet(item: $router.sheet) { sheet in
      Group {
        switch sheet {
        case .task(let task): TaskSheet(task, store: store)
        case .new(let new): TaskSheet(new, store: store)
        case .event(let event): EventSheet(event: event)
        case .note: NoteSheet()
        case .settings: PhoneSettings()
        case .project(let project): ProjectSheet(project)
        }
      }.environment(store).environment(router).preferredColorScheme(.dark).tint(KP.focus)
    }
    .modifier(PhoneQuestions())
    .onAppear { if case .project(let id) = store.screen { router.path = [.project(id)] } }
    .onOpenURL { url in
      switch PlanLink(url) {
      case .overview: store.screen = .overview
      case .focus: store.screen = .focus
      case .projects: store.screen = .search
      case .newTask: router.sheet = .new(NewTask())
      case .note: router.sheet = .note
      case nil: break
      }
    }
  }
}

/// The running timer above the tabs.
struct TimerBar: View {
  @Environment(Store.self) private var store
  @Environment(\.tabViewBottomAccessoryPlacement) private var placement
  var body: some View {
    let ink = store.running ? KP.focus : KP.warning
    HStack(spacing: 12) {
      Button {
        store.screen = .focus
      } label: {
        HStack(spacing: 12) {
          VStack(alignment: .leading, spacing: 6) {
            Text(store.current?.title ?? "").font(.system(size: 15)).foregroundStyle(.white)
              .lineLimit(1)
            if placement != .inline {
              GeometryReader { g in
                Capsule().fill(KP.control).overlay(alignment: .leading) {
                  Capsule().fill(ink).frame(width: g.size.width * (1 - store.fraction))
                }
              }.frame(height: 4)
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
          Text(store.timerText).font(.system(size: 18, weight: .semibold)).monospacedDigit()
            .foregroundStyle(ink)
        }.contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityHint("Opens the timer")
      Button {
        store.toggleTimer()
      } label: {
        Image(systemName: store.running ? "pause.fill" : "play.fill").font(.system(size: 18))
          .foregroundStyle(.white).frame(width: 40, height: 44).contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityLabel(store.running ? "Pause" : "Resume")
    }.padding(.leading, 18).padding(.trailing, 8).frame(maxHeight: .infinity)
      .background(store.running ? KP.focusTint : KP.warningTint)
  }
}

/// A task is due or the time is over.
struct PhoneAlarm: View {
  @Environment(Store.self) private var store
  var body: some View {
    if let alarm = store.alarm, let name = store.alarmName {
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 12) {
          AlarmBell(color: store.alarmColor, side: 40)
          VStack(alignment: .leading, spacing: 1) {
            Text(store.alarmTitle + " · " + store.alarmDetail).font(.footnote)
              .foregroundStyle(KP.secondary)
            Text(name).font(.headline).lineLimit(2)
          }
          Spacer(minLength: 0)
          Button {
            store.dismissAlarm()
          } label: {
            Image(systemName: "xmark").frame(width: 36, height: 36).contentShape(Rectangle())
          }.buttonStyle(.plain).accessibilityLabel("Dismiss alarm")
        }
        HStack(spacing: 8) {
          if alarm.isStart {
            WideButton(title: "Start", icon: "play.fill", fill: KP.focus, ink: .black) {
              store.startAlarm()
            }
          } else {
            WideButton(title: "+5m") { store.extendFocus(5) }
          }
          WideButton(title: "Snooze") { store.snoozeAlarm() }
          if !alarm.isStart {
            WideButton(title: "Done", icon: "checkmark", fill: KP.focus, ink: .black) {
              store.complete()
            }
          }
        }
      }.padding(14).background(KP.raised, in: RoundedRectangle(cornerRadius: 24))
        .overlay { AlarmOutline(color: store.alarmColor, radius: 24) }
        .transition(.move(edge: .top).combined(with: .opacity))
    }
  }
}

/// A pill as wide as there is room.
struct WideButton: View {
  var title: String
  var icon: String?
  var fill: Color = KP.control
  var ink: Color = .white
  var height: CGFloat = 44
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        if let icon { Image(systemName: icon).font(.system(size: 14, weight: .semibold)) }
        Text(title).lineLimit(1).minimumScaleFactor(0.8)
      }.font(.system(size: 16, weight: .medium)).foregroundStyle(ink)
        .padding(.horizontal, 12).frame(maxWidth: .infinity).frame(height: height)
        .background(fill, in: Capsule()).contentShape(Capsule())
    }.buttonStyle(PressStyle())
  }
}

private struct PhoneQuestions: ViewModifier {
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
        Text(
          "The time for “\(store.current?.title ?? "")” was over and KronPal was closed since "
            + "\(store.sessionLabel(start)). The time before that is saved.")
      }
      .alert(
        "Something went wrong", isPresented: Binding(get: { message != nil }, set: { _ in clear() })
      ) {
        Button("OK") { clear() }
      } message: {
        Text(message ?? "")
      }
  }
  private var message: String? {
    store.errorMessage ?? store.syncErrors.values.first
  }
  private func clear() {
    store.errorMessage = nil
    store.syncErrors = [:]
  }
}
