import SwiftUI

struct PhoneFocus: View {
  @Environment(Store.self) private var store
  @Environment(PhoneRouter.self) private var router
  @State private var choosing = false

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 0) {
          DayStrip(hours: 6).padding(.horizontal, 24)
          if let task = store.current {
            FocusRing(size: 236).padding(.top, 16)
            TimerControls().padding(.top, 16)
            VStack(spacing: 24) {
              working(task)
              if let next = store.next { row(next, isNext: true) }
              Button("Switch task", systemImage: "arrow.left.arrow.right") { choosing = true }
                .font(.system(size: 15)).foregroundStyle(KP.secondary).frame(minHeight: 44)
                .buttonStyle(.plain)
            }.padding(.horizontal, 24).padding(.top, 20)
          } else {
            idle.padding(.horizontal, 24).padding(.top, 32)
          }
        }.padding(.bottom, 24)
      }.background(KP.canvas).screenTitle("Focus").toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("Write down a thought", systemImage: "pencil") { router.sheet = .note }
            .tint(.white)
        }
      }
    }
    .sheet(isPresented: $choosing) {
      ChooseTask().environment(store).preferredColorScheme(.dark).tint(KP.focus)
    }
    // Opened from a time block, which offers its tasks.
    .onChange(of: store.choosing, initial: true) {
      if store.choosing { choosing = true }
    }
    .onChange(of: choosing) { if !choosing { store.leaveFocus() } }
  }

  private func working(_ task: WorkItem) -> some View {
    VStack(spacing: 8) {
      PhoneTaskRow(
        task: task, subtitle: store.project(task.projectID)?.name ?? "Inbox",
        trailing: KP.duration(Int(store.elapsed / 60)) + " done")
      if let steps = store.steps(of: task) {
        VStack(spacing: 6) {
          ForEach(steps.rows) { step in
            PhoneTaskRow(task: step.item).padding(.leading, CGFloat(step.depth) * 20)
          }
        }.indented()
      }
    }
  }

  @ViewBuilder private func row(_ item: AgendaItem, isNext: Bool = false) -> some View {
    let time = (isNext ? "Next, " : "") + KP.time(item.start) + "–" + KP.time(item.end)
    switch item {
    case .event(let event): PhoneEventRow(event: event, subtitle: time)
    case .task(let task): PhoneTaskRow(task: task, subtitle: time)
    case .block(let block, let name):
      if let task = store.openTasks(in: block, limit: 1).first {
        PhoneTaskRow(task: task, subtitle: time + " · " + name)
      }
    }
  }

  @ViewBuilder private var idle: some View {
    VStack(spacing: 20) {
      if let done = store.lastCompleted {
        VStack(spacing: 8) {
          Image(systemName: "checkmark").font(.system(size: 34, weight: .medium))
            .foregroundStyle(.black).frame(width: 88, height: 88).background(KP.focus, in: Circle())
            .popIn(KP.focus)
          Text("Completed").font(.system(size: 24, weight: .semibold)).padding(.top, 8)
          Text(done.title).foregroundStyle(KP.secondary)
        }.padding(.bottom, 8)
      }
      if let item = store.nextItems.first(where: { store.taskToStart($0) != nil }),
        let task = store.taskToStart(item)
      {
        VStack(spacing: 4) {
          Text(item.start > store.now ? "Next at " + KP.time(item.start) : "Planned for now")
            .foregroundStyle(KP.secondary)
          Text(task.title).font(.system(size: 22, weight: .medium))
            .foregroundStyle(store.color(task).ink).multilineTextAlignment(.center)
          Text(KP.duration(task.minutes) + " planned").foregroundStyle(KP.secondary)
        }
        WideButton(title: "Start focus", icon: "play.fill", fill: KP.focus, ink: .black, height: 52) {
          store.start(task)
        }
        WideButton(title: "Choose another", fill: KP.raised) { choosing = true }
      } else {
        Text("Nothing else scheduled").foregroundStyle(KP.secondary)
        WideButton(title: "Choose a task", fill: KP.focus, ink: .black, height: 52) {
          choosing = true
        }
      }
      if case .event(let event) = store.next { row(.event(event)) }
    }.frame(maxWidth: .infinity)
  }
}

/// The time left as a ring that empties.
struct FocusRing: View {
  @Environment(Store.self) private var store
  let size: CGFloat
  var body: some View {
    let width = size * 0.063
    ZStack {
      Circle().strokeBorder(KP.raised, lineWidth: width)
      Circle().inset(by: width / 2).trim(from: 0, to: min(1, store.fraction))
        .stroke(store.running ? KP.focus : KP.warning, lineWidth: width)
        .rotationEffect(.degrees(-90))
        .animation(KP.motion(.smooth(duration: 0.5)), value: store.planned)
        .animation(.easeOut(duration: 0.25), value: store.running)
      VStack(spacing: 2) {
        Text(store.timerText).font(.system(size: size * 0.22, weight: .bold)).monospacedDigit()
          .lineLimit(1).minimumScaleFactor(0.5).contentTransition(.numericText())
          .animation(KP.motion(.snappy(duration: 0.3)), value: store.planned)
        Text(store.focusCaption).font(.system(size: 16, weight: store.running ? .regular : .semibold))
          .foregroundStyle(store.running ? KP.secondary : KP.warning)
      }.padding(.horizontal, width * 2)
    }.frame(width: size, height: size).accessibilityElement(children: .combine)
  }
}

/// Every open task, by project, to start one.
private struct ChooseTask: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  @State private var place: FocusPlace?
  var body: some View {
    let place = place ?? store.currentPlace
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          Picker(
            "Project", selection: Binding { place.projectID } set: {
              self.place = FocusPlace(projectID: $0)
            }
          ) {
            Text("Inbox").tag(UUID?.none)
            ForEach(store.activeProjects) { Text($0.name).tag(UUID?.some($0.id)) }
          }.pickerStyle(.menu).padding(.leading, -12)
          let lists = store.focusLists(in: place).filter { !$0.tasks.isEmpty }
          if lists.isEmpty { Text("Nothing open here").foregroundStyle(KP.secondary) }
          ForEach(lists) { list in
            VStack(alignment: .leading, spacing: 8) {
              if let group = list.group { Text(group.name).font(.system(size: 17)) }
              ForEach(list.tasks) { choice($0) }
            }
          }
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
      }.navigationTitle("Start focus").navigationBarTitleDisplayMode(.inline).toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Close", systemImage: "xmark") { dismiss() }
        }
      }
    }
  }
  private func choice(_ task: WorkItem) -> some View {
    let hue = store.color(task)
    return Button {
      store.start(task)
      dismiss()
    } label: {
      HStack(spacing: 12) {
        Image(systemName: "play.fill").font(.system(size: 13)).frame(width: 20)
        VStack(alignment: .leading, spacing: 1) {
          Text(task.title).font(.system(size: 17)).lineLimit(1)
          if let status = store.status(task) {
            Text(status).font(.system(size: 13)).lineLimit(1)
              .foregroundStyle(store.overdue(task) ? KP.urgent : hue.ink)
          }
        }
        Spacer(minLength: 4)
        Text(KP.duration(task.minutes)).font(.system(size: 15))
      }.foregroundStyle(hue.ink).padding(.horizontal, 14).frame(minHeight: 52)
        .background(hue.tint, in: RoundedRectangle(cornerRadius: 12)).contentShape(Rectangle())
    }.buttonStyle(PressStyle())
  }
}
