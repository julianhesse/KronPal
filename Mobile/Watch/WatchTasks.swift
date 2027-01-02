import SwiftUI

/// What is open today, with how full the day is.
struct WatchToday: View {
  @Environment(Store.self) private var store
  var body: some View {
    let load = store.capacity(on: store.today)
    VStack(alignment: .leading, spacing: 6) {
      VStack(alignment: .leading, spacing: 5) {
        Text(KP.duration(load.minutes) + " planned").font(.system(size: 15, weight: .medium))
        LoadBar(store: store, spacing: 3, height: 6)
        if load.over {
          Text(store.freeLabel(on: store.today)).font(.system(size: 13))
            .foregroundStyle(KP.warning)
        }
      }.padding(.horizontal, 6).padding(.top, 10).accessibilityElement(children: .combine)
      // Only a hint. The task is fine where it is.
      if let move = store.suggestion(on: store.today) { FillingUp(move: move) }
      let tasks = store.todayTasks
      if tasks.isEmpty {
        Text("Nothing open today").font(.system(size: 15)).foregroundStyle(KP.secondary)
          .frame(maxWidth: .infinity).padding(.vertical, 12)
      }
      ForEach(tasks) { WatchTaskRow(task: $0) }
    }
  }
}

/// Brings back what was deleted by accident.
struct UndoDelete: View {
  @Environment(Store.self) private var store
  @Environment(WatchRouter.self) private var router
  var body: some View {
    // Undo takes back the last step, so there must not be another one since.
    if let (name, step) = router.deleted, store.history.undo.last?.id == step {
      HStack {
        Text("Deleted " + name).font(.system(size: 14)).lineLimit(1)
        Spacer(minLength: 4)
        Button("Undo") {
          store.undo()
          router.deleted = nil
        }.buttonStyle(.plain).font(.system(size: 15, weight: .semibold))
          .foregroundStyle(KP.focus).frame(minHeight: 40)
      }.padding(.horizontal, 16).background(KP.control, in: Capsule()).padding(.horizontal, 4)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
  }
}

private struct FillingUp: View {
  @Environment(Store.self) private var store
  let move: Move
  var body: some View {
    let isTomorrow = store.calendar.isDate(move.target, inSameDayAs: store.day(1))
    let name = isTomorrow ? "tomorrow" : move.target.formatted(.dateTime.weekday(.wide))
    VStack(alignment: .leading, spacing: 8) {
      Text(
        "Move \(move.task.title) to \(name) to "
          + (move.clears ? "keep your buffer free?" : "get \(KP.duration(move.relief)) back?")
      ).font(.system(size: 15)).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 6)
      WatchButton(title: "Move to " + name, fill: KP.warning, ink: .black) { store.move(move) }
      WatchButton(title: "Keep it", fill: KP.control) { store.keep(store.today) }
    }.padding(.vertical, 6)
  }
}

/// The circle ticks it off, the rest opens what can be done with it.
struct WatchTaskRow: View {
  @Environment(Store.self) private var store
  @Environment(WatchRouter.self) private var router
  let task: WorkItem
  var body: some View {
    let tone = store.color(task)
    HStack(spacing: 0) {
      Button {
        store.toggleDone(task)
      } label: {
        DoneMark(
          done: store.ticked(task), color: tone.ink, size: 20, part: store.stepCount(of: task)?.part
        ).frame(width: 42).frame(maxHeight: .infinity).contentShape(Rectangle())
      }.buttonStyle(PressStyle()).accessibilityLabel("Complete " + task.title)
      Button {
        router.path = [.options(task.id)]
      } label: {
        VStack(alignment: .leading, spacing: 0) {
          Text(task.title).font(.system(size: 17)).lineLimit(2)
          Text(line).font(.system(size: 14)).lineLimit(1)
            .foregroundStyle(store.overdue(task) ? KP.urgent : tone.ink)
        }.multilineTextAlignment(.leading)
          .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
          .contentShape(Rectangle())
      }.buttonStyle(.plain)
    }.foregroundStyle(tone.ink).padding(.vertical, 2).padding(.trailing, 8)
      .background(tone.tint, in: RoundedRectangle(cornerRadius: 14))
  }
  private var line: String {
    if store.current?.id == task.id { return store.lengthLabel(task) }
    if store.overdue(task) { return store.todayLine(task) }
    guard let start = task.start else { return "Anytime · " + store.lengthLabel(task) }
    return KP.time(start) + " · " + store.lengthLabel(task)
  }
}

struct WatchEventRow: View {
  @Environment(Store.self) private var store
  let event: Appointment
  var body: some View {
    let tone = store.color(event)
    HStack(spacing: 0) {
      Image(systemName: "calendar").font(.system(size: 18)).frame(width: 42)
      VStack(alignment: .leading, spacing: 0) {
        Text(event.title).font(.system(size: 17)).lineLimit(1)
        Text(store.leaveLabel(event)).font(.system(size: 14)).lineLimit(1)
      }.frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
    }.foregroundStyle(tone.ink).padding(.vertical, 2).padding(.trailing, 8)
      .background(tone.tint, in: RoundedRectangle(cornerRadius: 14))
      .accessibilityElement(children: .combine)
  }
}

struct TaskOptions: View {
  @Environment(Store.self) private var store
  @Environment(WatchRouter.self) private var router
  let id: UUID
  var body: some View {
    ScrollView {
      if let task = store.task(id) {
        VStack(spacing: 6) {
          Text(task.title).font(.system(size: 15)).foregroundStyle(store.color(task).ink)
            .multilineTextAlignment(.center)
          if store.current?.id != id {
            option("Start focus", "play.fill", KP.focus, .black) {
              store.start(task)
              router.path = []
            }
          }
          option("Edit") { router.sheet = .edit(task) }
          option("Add Above") { router.sheet = .add(next: id, edge: .top) }
          option("Add Below") { router.sheet = .add(next: id, edge: .bottom) }
          option("Delete", nil, KP.raised, KP.urgent) {
            store.delete(task)
            router.deleted = store.history.undo.last.map { (task.title, $0.id) }
            router.path = []
          }
        }.padding(.horizontal, 4)
      } else {
        // It was deleted on another device.
        Text("This task is gone").foregroundStyle(KP.secondary)
      }
    }
  }
  private func option(
    _ title: String, _ icon: String? = nil, _ fill: Color = KP.control, _ ink: Color = .white,
    action: @escaping () -> Void
  ) -> some View {
    WatchButton(title: title, icon: icon, fill: fill, ink: ink, height: 50, action: action)
  }
}

// MARK: Choosing

/// Today first, then every project.
struct ChooseFocus: View {
  @Environment(Store.self) private var store
  var body: some View {
    let today = store.todayTasks.filter { $0.id != store.current?.id }
    ScrollView {
      VStack(alignment: .leading, spacing: 6) {
        ForEach(today) { StartRow(task: $0) }
        Text("All tasks").font(.system(size: 15)).foregroundStyle(KP.secondary)
          .padding(.top, today.isEmpty ? 0 : 8).padding(.leading, 6)
        place("Inbox", .blue, nil)
        ForEach(store.activeProjects) { place($0.name, $0.color, $0.id) }
      }.padding(.horizontal, 2)
    }.navigationTitle("Start focus")
  }
  private func place(_ name: String, _ hue: Hue, _ id: UUID?) -> some View {
    NavigationLink(value: WatchPlace.list(FocusPlace(projectID: id))) {
      HStack(spacing: 10) {
        Circle().fill(id == nil ? KP.secondary : hue.ink).frame(width: 9, height: 9)
        Text(name).font(.system(size: 17)).lineLimit(1)
        Spacer(minLength: 4)
        Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(KP.secondary)
      }.padding(.horizontal, 14).frame(minHeight: 46)
        .background(KP.raised, in: RoundedRectangle(cornerRadius: 14))
    }.buttonStyle(.plain)
  }
}
struct FocusTasks: View {
  @Environment(Store.self) private var store
  let place: FocusPlace
  var body: some View {
    let lists = store.focusLists(in: place).filter { !$0.tasks.isEmpty }
    ScrollView {
      VStack(alignment: .leading, spacing: 6) {
        if lists.isEmpty { Text("Nothing open here").foregroundStyle(KP.secondary) }
        ForEach(lists) { list in
          if let group = list.group {
            Text(group.name).font(.system(size: 15)).foregroundStyle(KP.secondary).padding(.leading, 6)
          }
          ForEach(list.tasks) { StartRow(task: $0) }
        }
      }.padding(.horizontal, 2).frame(maxWidth: .infinity, alignment: .leading)
    }.navigationTitle(store.project(place.projectID)?.name ?? "Inbox")
  }
}
private struct StartRow: View {
  @Environment(Store.self) private var store
  let task: WorkItem
  var body: some View {
    let tone = store.color(task)
    Button {
      store.start(task)
    } label: {
      HStack(spacing: 0) {
        Image(systemName: "play.fill").font(.system(size: 13)).frame(width: 36)
        VStack(alignment: .leading, spacing: 0) {
          Text(task.title).font(.system(size: 17)).lineLimit(2)
          Text(KP.duration(task.minutes)).font(.system(size: 14))
        }.multilineTextAlignment(.leading)
          .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
      }.foregroundStyle(tone.ink).padding(.vertical, 2).padding(.trailing, 8)
        .background(tone.tint, in: RoundedRectangle(cornerRadius: 14))
    }.buttonStyle(PressStyle())
  }
}

// MARK: Editing

/// The crown changes the value that is outlined.
struct EditTask: View {
  enum Field { case length, start, day }
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  @State private var draft: TaskDraft
  @State private var field = Field.length
  @State private var turned = 0.0
  @FocusState private var focused: Bool
  init(_ task: WorkItem, store: Store) {
    // It may have changed since the sheet was opened.
    _draft = State(initialValue: TaskDraft(store.task(task.id) ?? task, store: store))
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 5) {
        TextFieldLink(prompt: Text("Name")) {
          Text(draft.title).font(.system(size: 17, weight: .medium)).lineLimit(1)
            .foregroundStyle(store.color(draft).ink)
        } onSubmit: {
          let name = $0.trimmingCharacters(in: .whitespacesAndNewlines)
          if !name.isEmpty { draft.title = name }
        }.buttonStyle(.plain).disabled(isReminder)
          .accessibilityHint(isReminder ? "Named in Apple Reminders" : "Renames the task")
        row(.length, "Length", KP.duration(draft.length))
        row(.start, "Start", draft.scheduled ? KP.time(draft.start) : "Anytime")
        row(.day, "Day", day)
      }.padding(.horizontal, 2)
        .focusable().focused($focused).focusEffectDisabled()
        .digitalCrownRotation(
          $turned, from: -1000, through: 1000, by: 1, sensitivity: .low, isContinuous: true,
          isHapticFeedbackEnabled: true
        )
        .onChange(of: turned.rounded()) { old, new in
          if abs(new - old) < 500 { turn(Int(new - old)) }
        }
        .onAppear { focused = true }
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.foregroundStyle(.white).tint(KP.control) }
          ToolbarItem(placement: .confirmationAction) {
            Button("Done") {
              draft.save(in: store)
              dismiss()
            }.foregroundStyle(KP.focus).tint(KP.control)
          }
        }
    }
  }

  private func row(_ id: Field, _ title: String, _ value: String) -> some View {
    Button {
      field = id
      focused = true
    } label: {
      HStack {
        Text(title).foregroundStyle(KP.secondary)
        Spacer(minLength: 4)
        Text(value).fontWeight(.medium).lineLimit(1).contentTransition(.numericText())
        if id == .start, field == .start, draft.scheduled {
          Button("Remove time", systemImage: "xmark.circle.fill", action: removeTime)
            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(KP.secondary)
        }
      }.font(.system(size: 16)).padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: 48)
        .background(KP.raised, in: RoundedRectangle(cornerRadius: 12)).overlay {
          if field == id {
            RoundedRectangle(cornerRadius: 12).strokeBorder(KP.focus, lineWidth: 2)
          }
        }
    }.buttonStyle(.plain).accessibilityElement(children: .ignore).accessibilityLabel(title)
      .accessibilityValue(value).accessibilityAdjustableAction { direction in
        field = id
        turn(direction == .increment ? 1 : -1)
      }.accessibilityActions {
        if id == .start, draft.scheduled { Button("Remove time", action: removeTime) }
      }
  }
  /// It stays on that day.
  private func removeTime() {
    if !isReminder {
      draft.deadline = store.day(0, from: draft.start)
      draft.due = true
    }
    draft.scheduled = false
  }
  /// Apple Reminders decides about the title and the deadline, and would take changes back.
  private var isReminder: Bool { store.task(draft.taskID)?.reminderID != nil }

  private var date: Date? { draft.scheduled ? draft.start : draft.due ? draft.deadline : nil }
  private var day: String {
    guard let date else { return draft.rhythm == nil ? "None" : "Repeats" }
    let day = store.day(0, from: date)
    if day == store.today { return "Today" }
    return day == store.day(1)
      ? "Tomorrow" : day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
  }
  private func turn(_ steps: Int) {
    switch field {
    case .length:
      // Up to the next five minutes, also from odd lengths.
      let base = steps > 0 ? draft.length / 5 : (draft.length + 4) / 5
      draft.length = min(1440, max(5, (base + steps) * 5))
    case .start:
      guard draft.scheduled else {
        let day = draft.due ? max(store.today, store.day(0, from: draft.deadline)) : store.today
        draft.start = day == store.today ? store.nextSlot : at(540, on: day)
        draft.scheduled = true
        return
      }
      let time = store.calendar.dateComponents([.hour, .minute], from: draft.start)
      let minute = (time.hour ?? 0) * 60 + (time.minute ?? 0)
      let base = steps > 0 ? minute / 15 : (minute + 14) / 15
      draft.start = at(min(95, max(0, base + steps)) * 15, on: draft.start)
    case .day:
      // The rhythm says when a habit without a time is due.
      guard draft.scheduled || draft.rhythm == nil && !isReminder else { return }
      let old = date.map { store.day(0, from: $0) }
      let new = old.map { $0 < store.today ? store.today : max(store.today, store.day(steps, from: $0)) }
        ?? store.today
      if draft.scheduled {
        let time = store.calendar.dateComponents([.hour, .minute], from: draft.start)
        draft.start = at((time.hour ?? 0) * 60 + (time.minute ?? 0), on: new)
      } else {
        draft.deadline = new
        draft.due = true
      }
    }
  }
  private func at(_ minute: Int, on day: Date) -> Date {
    store.calendar.date(
      bySettingHour: minute / 60, minute: minute % 60, second: 0, of: store.day(0, from: day)) ?? day
  }
}

/// Spoken or scribbled. It lands in the inbox unless another place is picked.
struct AddTask: View {
  enum Choice: Hashable { case place, length }
  private static let lengths = [5, 10, 15, 20, 30, 45, 60, 90, 120]
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  /// The task it goes above or below.
  let next: UUID?
  let edge: VerticalEdge
  @State private var title = ""
  @State private var project: UUID?
  @State private var minutes = 10
  @State private var path: [Choice] = []

  var body: some View {
    let isEmpty = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    NavigationStack(path: $path) {
      VStack(spacing: 6) {
        TextFieldLink(prompt: Text("New task")) {
          Text(title.isEmpty ? "New task" : title).font(.system(size: 17)).lineLimit(3)
            .foregroundStyle(title.isEmpty ? KP.secondary : .white)
            .multilineTextAlignment(.leading).padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(KP.raised, in: RoundedRectangle(cornerRadius: 12))
        } onSubmit: {
          title = $0
        }.buttonStyle(.plain)
        HStack(spacing: 6) {
          if let next, let task = store.task(next) {
            WatchLabel(title: store.project(task.projectID)?.name ?? "Inbox", fill: KP.surface)
          } else {
            WatchButton(title: store.project(project)?.name ?? "Inbox") { path = [.place] }
          }
          WatchButton(title: KP.duration(minutes)) { path = [.length] }
        }
        WatchButton(title: "Start focus", icon: "play.fill", fill: KP.focusTint, ink: KP.focus) {
          if let task = add() { store.start(task) }
        }.disabled(isEmpty)
      }.padding(.horizontal, 2)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.foregroundStyle(.white).tint(KP.control) }
          ToolbarItem(placement: .confirmationAction) {
            Button("Done") { add() }.foregroundStyle(KP.focus).tint(KP.control).disabled(isEmpty)
          }
        }
        .navigationDestination(for: Choice.self) { choice in
          switch choice {
          case .place:
            List {
              option("Inbox", project == nil) { project = nil }
              ForEach(store.activeProjects) { item in
                option(item.name, project == item.id) { project = item.id }
              }
            }
          case .length:
            List {
              ForEach(Self.lengths, id: \.self) { length in
                option(KP.duration(length), minutes == length) { minutes = length }
              }
            }
          }
        }
    }
  }
  private func option(_ title: String, _ isChosen: Bool, _ choose: @escaping () -> Void)
    -> some View
  {
    Button {
      choose()
      path = []
    } label: {
      HStack {
        Text(title).lineLimit(1)
        Spacer(minLength: 4)
        if isChosen { Image(systemName: "checkmark").foregroundStyle(KP.focus) }
      }
    }.accessibilityAddTraits(isChosen ? .isSelected : [])
  }
  @discardableResult private func add() -> WorkItem? {
    dismiss()
    return store.addTask(
      title.trimmingCharacters(in: .whitespacesAndNewlines), minutes: minutes, project: project,
      next: next, edge: edge)
  }
}

extension Store {
  /// Adds a task, if wanted right above or below another one of today. Then it is for today as well,
  /// as it would not show up there otherwise.
  @discardableResult func addTask(
    _ title: String, minutes: Int, project: UUID?, next: UUID?, edge: VerticalEdge
  ) -> WorkItem? {
    guard !title.isEmpty else { return nil }
    return undoable("New Task") {
      let item = addTask(
        title, projectID: project, estimate: minutes, deadline: next == nil ? nil : today)
      if let next { place(item.id, at: DropMark(item: .task(next), edge: edge)) }
      return task(item.id)
    }
  }
}
