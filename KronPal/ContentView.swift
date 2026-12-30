import Combine
import SwiftUI

struct ContentView: View {
  @Environment(Store.self) private var store
  #if os(macOS)
    @Environment(\.openWindow) private var openWindow
  #endif
  var body: some View {
    HStack(spacing: 0) {
      Sidebar()
      Group {
        switch store.screen {
        case .overview: OverviewScreen()
        case .inbox: InboxScreen()
        case .search: SearchScreen()
        case .focus: FocusScreen()
        case .project(let id): ProjectScreen(projectID: id)
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
        // The days on screen are midnights of the time zone.
        .id(store.calendar.timeZone)
    }.foregroundStyle(.white).background(.black).ignoresSafeArea()
      .frame(minWidth: 1080, minHeight: 680)
      .overlay(alignment: .bottom) {
        // The stack stays, so that what it holds can move in and out.
        ZStack {
          if store.screen != .focus, store.lastCompleted != nil, let next = store.next {
            HStack(spacing: 14) {
              let today = store.calendar.isDate(next.start, inSameDayAs: store.today)
              let when =
                today ? " at " + KP.time(next.start) : " · " + store.sessionLabel(next.start)
              switch next {
              case .task(let task):
                Text("Next: " + task.title + when)
                PillButton(title: "Start", fill: KP.focus, ink: .black) { store.focus(on: task) }
              case .block(let block, let name):
                Text("Next: " + name + when)
                PillButton(title: "Start", fill: KP.focus, ink: .black) { store.focus(on: block) }
              case .event(let event):
                Text("Next: " + event.title + when)
                if store.leaveTime(event) < event.start {
                  Text("Leave at " + KP.time(store.leaveTime(event))).foregroundStyle(KP.focus)
                }
              }
              Button {
                store.lastCompleted = nil
              } label: {
                Image(systemName: "xmark")
              }.buttonStyle(.plain).help("Dismiss")
            }.padding(14).background(KP.raised, in: RoundedRectangle(cornerRadius: 14)).padding(20)
              .transition(
                KP.motion(.default) == nil
                  ? .opacity : .move(edge: .bottom).combined(with: .opacity))
          }
        }.animation(
          .spring(duration: 0.4, bounce: 0.25),
          value: store.screen != .focus && store.lastCompleted != nil && store.next != nil)
      }
      .alert(
        "Were you still working?",
        isPresented: Binding(get: { store.awaySince != nil }, set: { _ in }),
        presenting: store.awaySince
      ) { start in
        Button("Yes, count \(KP.duration(Int(store.now.timeIntervalSince(start) / 60)))") {
          store.resolveAway(worked: true)
        }
        Button("No, leave it out", role: .cancel) { store.resolveAway(worked: false) }
      } message: { _ in
        Text(store.awayMessage)
      }
      .modifier(EventQuestion())
      .overlay { CelebrationOverlay() }
      .overlay(alignment: .top) {
        VStack(spacing: 10) {
          AlarmBanner()
          errorBanner
        }.padding(20)
          .animation(KP.motion(.spring(duration: 0.4, bounce: 0.2)), value: store.alarm)
      }
      #if os(macOS)
        .onAppear { FocusPip.shared.openMain = { openWindow(id: "main") } }
      #endif
  }
  @ViewBuilder private var errorBanner: some View {
    if let message = store.storageError ?? store.errorMessage {
      HStack(spacing: 12) {
        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(KP.warning)
        Text(message).lineLimit(3)
        if store.storageError == nil {
          Button {
            store.errorMessage = nil
          } label: {
            Image(systemName: "xmark")
          }.buttonStyle(.plain).help("Dismiss")
        }
      }.font(.system(size: 13)).padding(14)
        .background(KP.warningTint, in: RoundedRectangle(cornerRadius: 14))
        .frame(maxWidth: 600)
    }
  }
}
extension Store {
  var awayMessage: String {
    guard let start = awaySince, let current else { return "" }
    let day =
      calendar.isDate(start, inSameDayAs: today)
      ? "" : start.formatted(.dateTime.weekday(.wide)) + ", "
    return "KronPal was closed or your Mac was asleep since \(day)\(KP.time(start)), while "
      + "“\(current.title)” was running. The time before that is saved."
  }
}
struct Sidebar: View {
  @Environment(Store.self) var store
  @State private var adding = false
  @State fileprivate var archiveShown = false
  @State fileprivate var deleting: Project?
  @State private var name = ""
  @State private var color = Hue.blue
  @State private var due = false
  @State private var deadline: Date?
  func row(
    _ title: String, _ screen: Screen, _ icon: String? = nil, _ project: Project? = nil,
    count: Int? = nil
  ) -> some View {
    HStack(spacing: 10) {
        if let icon {
          Image(systemName: icon).font(.system(size: 16, weight: .medium)).foregroundStyle(
            store.screen == screen ? KP.focus : .white
          ).frame(width: 18)
        }
        if let project {
          Circle().fill(project.color.ink).frame(width: 10, height: 10).frame(width: 18)
        }
        Text(title).lineLimit(1)
        Spacer()
        if let count {
          Text("\(count)").font(.system(size: 12)).foregroundStyle(KP.secondary)
            .contentTransition(.numericText(value: Double(count)))
            .animation(KP.motion(.snappy), value: count)
        }
      }.padding(.horizontal, 9).frame(height: 32).background(
        store.screen == screen ? KP.control : .clear, in: RoundedRectangle(cornerRadius: 8)
      ).contentShape(Rectangle())
      // Not a button, because a button would swallow the drag.
      .onTapGesture { store.screen = screen }
      .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
      .accessibilityAction { store.screen = screen }
  }
  var body: some View {
    VStack(spacing: 2) {
      row("Overview", .overview, "calendar").modifier(OpensCalendar())
      row("Focus", .focus, "timer")
      row("Search", .search, "magnifyingglass").help("Search everything (⌘K)")
      let waiting = store.inbox.split().open.count(where: store.waits)
      row("Inbox", .inbox, "tray", count: waiting > 0 ? waiting : nil)
      HStack {
        Text("Projects")
        Spacer()
        Button {
          adding = true
        } label: {
          Image(systemName: "plus").frame(width: 20, height: 20)
        }.help("New project")
      }
      .font(.system(size: 13)).foregroundStyle(KP.secondary).padding(.horizontal, 7).padding(
        .top, 18
      ).padding(.bottom, 4)
      MarginScroll(margin: 12) {
        VStack(spacing: 2) {
          ForEach(store.activeProjects) { p in
            let open = store.tasks(in: p).count { $0.parentID == nil && store.waits($0) }
            row(p.name, .project(p.id), nil, p, count: open).planDrag(.project(p.id))
              .contextMenu {
              Button("Start focus…") { store.chooseFocus(in: FocusPlace(projectID: p.id)) }
              Button("Reserve time") { store.reserveAndShow(p.id) }
              Button("Archive project") { store.archive(p.id) }
              Button("Delete project…", role: .destructive) { deleting = p }
            }
          }
          archive
        }
      }
      SidebarTimer()
    }.buttonStyle(.plain).font(.system(size: 14)).padding(.horizontal, 12).padding(.bottom, 12)
      .padding(.top, 56).frame(width: 232).background(KP.surface)
      .confirmationDialog(
        "Delete “\(deleting?.name ?? "")”?",
        isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
        presenting: deleting
      ) { project in
        Button("Delete project", role: .destructive) { store.deleteProject(project.id) }
      } message: { _ in
        Text("Its tasks, notes and invested time will be deleted too. This can’t be undone.")
      }
      .sheet(isPresented: $adding) {
        VStack(alignment: .leading, spacing: 16) {
          Text("New project").font(.title2)
          TextField("Project name", text: $name)
          ColorPalette(selection: color) { color = $0 }
          Toggle("Set deadline", isOn: $due)
          if due {
            DatePicker(
              "Deadline",
              selection: Binding(get: { deadline ?? store.today }, set: { deadline = $0 }),
              displayedComponents: .date)
          }
          HStack {
            Spacer()
            Button("Cancel") { adding = false }.keyboardShortcut(.cancelAction)
            Button("Create") {
              let p = Project(
                name: name, color: color, deadline: due ? deadline ?? store.today : nil)
              store.data.projects.append(p)
              store.screen = .project(p.id)
              adding = false
              name = ""
              due = false
              deadline = nil
            }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
              .keyboardShortcut(.defaultAction)
          }
        }.padding(24).frame(width: 410)
      }
  }
}
extension Sidebar {
  /// Archived projects, behind one line below the others.
  @ViewBuilder fileprivate var archive: some View {
    let projects = store.archivedProjects
    if !projects.isEmpty {
      Button {
        archiveShown.toggle()
      } label: {
        HStack(spacing: 10) {
          Image(systemName: archiveShown ? "chevron.down" : "chevron.right")
            .font(.system(size: 11, weight: .semibold)).frame(width: 18)
          Text("Archived")
          Spacer()
          Text("\(projects.count)").font(.system(size: 12))
        }.font(.system(size: 13)).foregroundStyle(KP.secondary).padding(.horizontal, 9)
          .frame(height: 32).contentShape(Rectangle())
      }.help(archiveShown ? "Hide archived projects" : "Show archived projects")
      if archiveShown {
        ForEach(projects) { p in
          row(p.name, .project(p.id), nil, p).opacity(store.screen == .project(p.id) ? 1 : 0.6)
            .contextMenu {
              Button("Restore project") { store.unarchive(p.id) }
              Button("Delete project…", role: .destructive) { deleting = p }
            }
        }
      }
    }
  }
}
/// A plain check that gets its circle once the task is done.
private struct TimerCheck: View {
  let done: Bool
  var body: some View {
    ZStack {
      Circle().fill(KP.focus).frame(width: 22, height: 22)
        .scaleEffect(done ? 1 : 0.2).opacity(done ? 1 : 0)
      Image(systemName: "checkmark").bold().foregroundStyle(done ? .black : .white)
        .scaleEffect(done ? 0.8 : 1)
    }.frame(width: 24, height: 24)
      .animation(KP.motion(.spring(duration: 0.35, bounce: 0.5)), value: done)
      .burst(KP.focus, on: done ? 1 : 0).contentShape(Rectangle())
  }
}
/// The running timer. Once its task is done, the card stays for a moment to show the tick.
struct SidebarTimer: View {
  @Environment(Store.self) var store
  /// The finished task whose moment is over.
  @State private var left: UUID?
  @State private var glows = 0
  private static let linger = Duration.seconds(1.6)

  private var finished: WorkItem? {
    guard store.current == nil, let last = store.lastCompleted, last.id != left,
      let task = store.task(last.id), store.ticked(task)
    else { return nil }
    return task
  }
  var body: some View {
    VStack(spacing: 0) {
      if store.screen != .focus, let task = store.current ?? finished {
        card(task, done: store.current == nil)
          .transition(
            KP.motion(.default) == nil
              ? .opacity : .scale(scale: 0.92, anchor: .bottom).combined(with: .opacity))
      }
    }
    .onChange(of: finished?.id) { _, id in
      if id != nil, KP.motion(.default) != nil { glows += 1 }
    }
    .task(id: store.lastCompleted?.id) {
      left = nil
      guard let id = store.lastCompleted?.id else { return }
      try? await Task.sleep(for: Self.linger)
      guard !Task.isCancelled else { return }
      withAnimation(KP.motion(.smooth(duration: 0.35))) { left = id }
    }
  }
  private func card(_ task: WorkItem, done: Bool) -> some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack {
        Text(done ? "Done" : store.timerText).font(.system(size: 24, weight: .bold))
          .monospacedDigit().foregroundStyle(KP.focus)
          .contentTransition(.opacity)
          .animation(KP.motion(.easeOut(duration: 0.2)), value: done)
        Spacer()
        Button {
          store.toggleTimer()
        } label: {
          // Keeps the pause sign while it fades out.
          Image(systemName: store.running || done ? "pause.fill" : "play.fill").frame(
            width: 24, height: 24
          ).contentShape(Rectangle())
        }.help(store.running ? "Pause" : "Resume")
          .accessibilityLabel(store.running ? "Pause" : "Resume")
          .opacity(done ? 0 : 1).accessibilityHidden(done)
          .animation(.easeOut(duration: 0.15), value: done)
        Button {
          store.complete()
        } label: {
          TimerCheck(done: done)
        }.help("Complete").accessibilityLabel(done ? "Completed" : "Complete task")
      }.buttonStyle(PressStyle())
      Text(task.title).lineLimit(1)
      GeometryReader { g in
        // Without a session nothing is left, so finishing fills the bar.
        Capsule().fill(KP.control).overlay(alignment: .leading) {
          Capsule().fill(KP.focus).frame(width: g.size.width * (1 - store.fraction))
            .animation(KP.motion(.smooth(duration: 0.4)), value: store.planned)
        }
      }.frame(height: 4)
    }.padding(14)
      .background {
        let shape = RoundedRectangle(cornerRadius: 14)
        shape.fill(KP.focusTint).keyframeAnimator(initialValue: 0.0, trigger: glows) {
          view, glow in
          view.overlay { shape.fill(KP.focus.opacity(0.28 * glow)) }
        } keyframes: { _ in
          CubicKeyframe(1, duration: 0.15)
          CubicKeyframe(0, duration: 0.7)
        }
      }
      .onTapGesture { store.screen = .focus }
      // Nothing left to press while it says goodbye.
      .allowsHitTesting(!done)
  }
}
#if os(macOS) && DEBUG
  @MainActor func renderSnapshot(_ store: Store) async {
    let args = CommandLine.arguments
    guard let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count else { return }
    defer { NSApp.terminate(nil) }
    try? await Task.sleep(for: .milliseconds(300))
    let w: NSWindow
    if let main = NSApp.windows.first(where: { $0.contentView != nil && $0.frame.width > 900 }) {
      w = main
    } else {
      w = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
        styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
        backing: .buffered, defer: false)
      w.titleVisibility = .hidden
      w.titlebarAppearsTransparent = true
      w.contentView = NSHostingView(
        rootView: ContentView().environment(store).preferredColorScheme(.dark))
    }
    NSApp.activate(ignoringOtherApps: true)
    w.makeKeyAndOrderFront(nil)
    w.setContentSize(NSSize(width: 1440, height: 900))
    try? await Task.sleep(for: .milliseconds(500))
    guard let root = w.contentView?.superview else { return }
    root.layoutSubtreeIfNeeded()
    guard let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { return }
    root.cacheDisplay(in: root.bounds, to: rep)
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(
      (args[i + 1] as NSString).lastPathComponent)
    guard
      let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 1440, pixelsHigh: 900, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0), let context = NSGraphicsContext(bitmapImageRep: bitmap)
    else { return }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    rep.draw(in: NSRect(x: 0, y: 0, width: 1440, height: 900))
    NSGraphicsContext.restoreGraphicsState()
    do {
      try bitmap.representation(using: .png, properties: [:])?.write(to: path)
      print(path.path)
      fflush(stdout)
    } catch { print(error) }
  }
#endif
