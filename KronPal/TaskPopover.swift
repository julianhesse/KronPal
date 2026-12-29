import SwiftUI

/// Editable copy of a task. Nothing reaches the store until `save`.
struct TaskDraft: Equatable {
  var taskID: UUID?
  /// The task as it was when editing began.
  private var original: WorkItem?
  var title = ""
  var projectID: UUID?
  var groupID: UUID?
  var parentID: UUID?
  var estimate = "30"
  var scheduled = false
  var start: Date
  /// Minutes blocked on the calendar.
  var length = 30 {
    didSet { if Int(estimate) == oldValue { estimate = String(length) } }
  }
  var due = false
  var deadline: Date
  /// Nil for a task that is done once.
  var rhythm: Rhythm?
  var lastDone: Day?
  var notes = ""
  var tags: [String] = []
  /// A tag that is still being typed.
  var newTag = ""
  var important = false
  private var oldRhythm: Rhythm?
  private var oldLastDone: Day?

  init(start: Date) {
    self.start = start
    deadline = start
  }
  init(_ task: WorkItem, store: Store) {
    taskID = task.id
    original = task
    title = task.title
    projectID = task.projectID
    groupID = task.groupID
    parentID = task.parentID
    estimate = String(task.estimate)
    scheduled = task.start != nil
    start = task.start ?? store.freeSlot(task.minutes)
    length = task.minutes
    due = task.deadline != nil
    deadline = task.deadline ?? store.today
    rhythm = store.data.habits.first { $0.taskID == task.id }?.rhythm
    lastDone = store.habitDays(task.id).last
    (oldRhythm, oldLastDone) = (rhythm, lastDone)
    (notes, tags, important) = (task.notes, task.tags, task.important)
  }

  /// Subtasks and tasks from Apple Reminders cannot repeat.
  func canRepeat(in store: Store) -> Bool {
    store.task(taskID).map(store.canRepeat) ?? true
  }
  /// How the habit is going with what was changed here.
  func habit(_ rhythm: Rhythm, in store: Store) -> HabitState {
    let today = Day(store.today, in: store.calendar)
    var days = taskID.map(store.habitDays) ?? []
    if lastDone != oldLastDone {
      days.removeAll { $0 == oldLastDone || $0 == lastDone }
      if let lastDone { days.append(lastDone) }
      days.sort()
    }
    let since = store.data.habits.first { $0.taskID == taskID && $0.rhythm == rhythm }?.since
    return HabitState(rhythm, since: since ?? today, days: days, today: today)
  }

  /// A new task with notes but no title gets a neutral one, so the notes are never thrown away.
  var name: String {
    let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty && original == nil ? WorkItem.fallbackTitle(notes: notes) : name
  }
  var end: Date { start.addingTimeInterval(Double(length) * 60) }
  var validEstimate: Int? { Int(estimate).flatMap { (1...525_600).contains($0) ? $0 : nil } }

  /// Sets the end by time of day. An end before the start means the next day.
  mutating func setEnd(_ date: Date, calendar: Calendar) {
    let time = calendar.dateComponents([.hour, .minute], from: date)
    // Not a difference of two times of day, which is wrong when the clocks change in between.
    guard let end = calendar.nextDate(after: start, matching: time, matchingPolicy: .nextTime)
    else { return }
    length = max(1, Int((end.timeIntervalSince(start) / 60).rounded(.up)))
  }

  @discardableResult func save(in store: Store, as action: String? = nil) -> WorkItem? {
    store.undoable(action ?? (taskID == nil ? "New Task" : "Edit")) { write(to: store) }
  }
  private func write(to store: Store) -> WorkItem? {
    guard let original else {
      guard !name.isEmpty else { return nil }
      let place = store.openPlace(projectID, groupID)
      let parent = store.task(parentID).flatMap { store.data.archive.contains($0) ? nil : $0.id }
      let item = store.addTask(
        name, projectID: place.project, groupID: place.group, parentID: parent,
        estimate: validEstimate ?? length)
      store.update(item.id) { $0 = applied(to: $0, in: store) }
      saveHabit(item.id, in: store)
      return store.task(item.id)
    }
    // A task deleted while its popover was open must not come back.
    guard let current = store.task(original.id) else { return nil }
    if original.projectID != projectID || original.groupID != groupID {
      // If its new place is archived by now, the task stays where it is.
      if !store.data.archive.contains(projectID, groupID) {
        store.assign(current, projectID: projectID, groupID: groupID)
      }
    }
    // Only what was edited here. The task may have been synced or scheduled in the meantime.
    let old = TaskDraft(original, store: store).applied(to: original, in: store)
    let new = applied(to: original, in: store)
    if old != new { store.update(original.id) { $0.apply(from: old, to: new) } }
    saveHabit(original.id, in: store)
    return store.task(original.id)
  }
  private func saveHabit(_ id: UUID, in store: Store) {
    if rhythm != oldRhythm { store.setRhythm(id, rhythm) }
    if lastDone != oldLastDone { store.moveHabitEntry(id, from: oldLastDone, to: lastDone) }
  }
  private func applied(to item: WorkItem, in store: Store) -> WorkItem {
    var item = item
    if !name.isEmpty { item.title = name }
    item.estimate = validEstimate ?? item.estimate
    item.start = scheduled ? start : nil
    item.duration = scheduled && length != item.estimate ? length : nil
    // The rhythm says when a habit is due.
    let repeats = rhythm != nil && canRepeat(in: store)
    item.deadline = due && !repeats ? store.day(0, from: deadline) : nil
    if notes != item.notes { item.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines) }
    item.tags = store.known(tags + Tag.split(newTag))
    item.important = important
    return item
  }
}

extension WorkItem {
  /// Says nothing about the notes, as AI apps can see titles but not always notes. Empty if there
  /// are none, as then nothing would be lost.
  static func fallbackTitle(notes: String) -> String {
    notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : "Untitled task"
  }
}

extension Store {
  /// The next quarter hour, a friendly default when a task gets a time.
  var nextSlot: Date {
    Date(timeIntervalSinceReferenceDate: ceil(clock.read().timeIntervalSinceReferenceDate / 900) * 900)
  }
}

/// One open editor per screen, attached to the thing that was clicked.
@Observable final class TaskEditor {
  enum Anchor: Hashable {
    case block(UUID, Date)
    case panel(UUID)
    case row(UUID)
    /// A new task, attached to the day it was started on.
    case slot(Date)
    case button
  }
  var draft: TaskDraft?
  /// Set instead of `draft` while an event is edited.
  var event: EventDraft?
  var isOpen: Bool { draft != nil || event != nil }
  /// What the new event was before, as a task has more to it, such as its tags.
  @ObservationIgnored private var switched: TaskDraft?
  /// Whether a new task can become an event.
  @ObservationIgnored var offersEvents = false
  private(set) var anchor: Anchor?
  /// The time block whose popover is open. Its changes are saved right away.
  private(set) var openBlock: Anchor?
  /// Counts openings, so a popover that is still closing notices when it is opened again.
  private(set) var openings = 0
  /// The calendar task clicked last. Stays selected after its popover closes, so that it can be
  /// resized, until something else is clicked.
  private(set) var selected: UUID?
  /// The hours of the day the calendar is scrolled to.
  @ObservationIgnored var visibleHours: ClosedRange<Double> = 0...24
  @ObservationIgnored private var closedAt: TimeInterval = 0
  /// The click that dismisses a popover must not also create a task.
  var justClosed: Bool { ProcessInfo.processInfo.systemUptime - closedAt < 0.3 }

  /// Other popovers report closing too, so their dismissing click is ignored as well.
  func noteClosed() { closedAt = ProcessInfo.processInfo.systemUptime }
  func open(_ new: TaskDraft, at place: Anchor, in store: Store) {
    close(in: store)
    deselect()
    draft = new
    anchor = place
    openings += 1
    if case .block(let id, _) = place { selected = id }
  }
  func open(_ new: EventDraft, at place: Anchor, in store: Store) {
    close(in: store)
    deselect()
    event = new
    anchor = place
    openings += 1
    if case .block(let id, _) = place { selected = id }
  }
  /// Keeps what was typed, and the time.
  func makeEvent(in store: Store) {
    guard let old = draft else { return }
    var new = EventDraft(start: old.start, length: old.length, in: store)
    (new.title, new.notes) = (old.title, old.notes)
    (draft, event, switched) = (nil, new, old)
  }
  func makeTask() {
    guard let old = event else { return }
    var new = switched ?? TaskDraft(start: old.start)
    (new.start, new.title, new.notes) = (old.start, old.title, old.notes)
    // The estimate follows, unless it was different on purpose.
    new.length = old.length
    new.scheduled = true
    (draft, event, switched) = (new, nil, nil)
  }
  func showBlock(_ id: UUID, on day: Date, in store: Store) {
    close(in: store)
    selected = id
    openBlock = .block(id, day)
  }
  func select(_ id: UUID) { selected = id }
  func deselect() { selected = nil }
  func close(in store: Store, save: Bool = true) {
    if openBlock != nil {
      openBlock = nil
      noteClosed()
    }
    switched = nil
    if let old = event {
      event = nil
      anchor = nil
      noteClosed()
      guard save else { return }
      let saved = store.save(old)
      // A new time comes with a new ID.
      if old.original == nil || selected == old.original?.id { selected = saved?.id ?? selected }
      return
    }
    guard let old = draft else { return }
    var new = false
    if case .slot = anchor { new = true }
    draft = nil
    anchor = nil
    noteClosed()
    guard save else { return }
    if new { create(old, in: store) } else { old.save(in: store) }
  }
  /// Escape drops what was changed about a task, but keeps a new one that has a name.
  func escape(in store: Store) { close(in: store, save: draft?.taskID == nil && event?.original == nil) }
  /// Deletes a task and closes its popover. What was typed there comes back with undo.
  func delete(_ task: WorkItem, in store: Store) {
    close(in: store)
    if selected == task.id { deselect() }
    store.delete(task)
  }
  /// Saves a task made on the calendar and selects it, so that it can be resized right away.
  func create(_ new: TaskDraft, in store: Store) {
    selected = new.save(in: store)?.id
  }
}

/// Saves open edits when the screen goes away, the app quits or the time zone changes.
private struct FinishesEditing: ViewModifier {
  @Environment(Store.self) private var store
  @State private var id = UUID()
  let isDetail: Bool
  let finish: () -> Void
  func body(content: Content) -> some View {
    content.onAppear {
      store.editors[id] = finish
      if isDetail { store.detailEditors[id] = finish }
    }.onDisappear {
      store.editors[id] = nil
      store.detailEditors[id] = nil
      finish()
    }
  }
}
extension View {
  /// Closes and saves the popovers of an editor in time. A new task is not there yet, so nothing can
  /// take it away.
  func finishes(_ editor: TaskEditor, in store: Store) -> some View {
    finishesEditing { editor.close(in: store) }
      .finishesEditing(isDetail: true) {
        if editor.draft?.taskID != nil { editor.close(in: store) }
      }
  }
  /// Command-D deletes the task that is selected. An open popover has its own button for that.
  func deletesTask(_ delete: @escaping () -> Void) -> some View {
    background {
      Button("Delete task", action: delete).keyboardShortcut("d").opacity(0)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
  }
  /// `isDetail` is for text about a task that undo or delete could take away.
  func finishesEditing(isDetail: Bool = false, _ finish: @escaping () -> Void) -> some View {
    modifier(FinishesEditing(isDetail: isDetail, finish: finish))
  }
}

private struct TaskPopoverAnchor: ViewModifier {
  @Environment(Store.self) var store
  @Environment(TaskEditor.self) var editor
  let place: TaskEditor.Anchor
  let edge: Edge
  func body(content: Content) -> some View {
    content.popover(
      isPresented: Binding(
        get: { editor.anchor == place },
        set: { if !$0 && editor.anchor == place { editor.close(in: store) } }), arrowEdge: edge
    ) {
      EditorPopover(place: place, isEvent: editor.event != nil)
        .environment(store).environment(editor)
    }
  }
}
private struct BlockPopoverAnchor: ViewModifier {
  @Environment(Store.self) var store
  @Environment(TaskEditor.self) var editor
  let id: UUID
  let day: Date
  func body(content: Content) -> some View {
    let place = TaskEditor.Anchor.block(id, day)
    content.popover(
      isPresented: Binding(
        get: { editor.openBlock == place },
        set: { if !$0 && editor.openBlock == place { editor.close(in: store) } }),
      arrowEdge: .trailing
    ) {
      TimeBlockPopover(id: id).environment(store).environment(editor)
    }
  }
}
extension View {
  func blockPopover(_ id: UUID, on day: Date) -> some View {
    modifier(BlockPopoverAnchor(id: id, day: day))
  }
  func taskPopover(_ place: TaskEditor.Anchor, edge: Edge = .trailing) -> some View {
    modifier(TaskPopoverAnchor(place: place, edge: edge))
  }
}

struct TaskPopover: View {
  @Environment(Store.self) var store
  @Environment(TaskEditor.self) var editor
  let place: TaskEditor.Anchor
  @State var draft: TaskDraft
  @FocusState private var line: TaskLine?
  @State private var titleSelection: TextSelection?

  private var hue: Tone { store.color(draft) }

  var body: some View {
    let task = store.task(draft.taskID)
    let reminder = task.flatMap { store.isSyncedReminder($0) ? $0 : nil }
    let ticked = task.map(store.ticked) == true
    VStack(alignment: .leading, spacing: 10) {
      if task == nil { EntryKind() }
      HStack(spacing: 10) {
        Capsule().fill(hue.ink).frame(width: 4)
        VStack(alignment: .leading, spacing: 10) {
          HStack(alignment: .firstTextBaseline, spacing: 10) {
            if let reminder {
              Text(reminder.title).textSelection(.enabled).lineLimit(4)
              Spacer(minLength: 0)
            } else {
              TextField(
                "New task", text: $draft.title, selection: $titleSelection, axis: .vertical
              ).textFieldStyle(.plain)
                .lineLimit(1...4).focused($line, equals: .title)
                .onSubmit { editor.close(in: store) }
                .onKeyPress(keys: [.return], phases: .down) { press in
                  if press.modifiers.contains(.shift) {
                    line = .notes
                  } else {
                    editor.close(in: store)
                  }
                  return .handled
                }
            }
            ImportantButton(important: $draft.important)
          }.font(.system(size: 17, weight: .semibold))
          NotesField(text: $draft.notes, line: $line).nextLine { line = .tags }
          TagField(tags: $draft.tags, typed: $draft.newTag, line: $line)
            .nextLine {
              line = reminder == nil ? .title : .notes
              // Focusing selects everything, and the next key would replace the title.
              Task { titleSelection = TextSelection(insertionPoint: draft.title.endIndex) }
            }
        }.padding(.vertical, 10)
      }.fixedSize(horizontal: false, vertical: true).modifier(PopoverCard())
      WhenFields(draft: $draft).padding(.vertical, 10).modifier(PopoverCard())
      VStack(spacing: 8) {
        HStack {
          Text("Project")
          Spacer()
          projectMenu
        }
        Divider()
        HStack {
          Text("Estimate")
          Spacer()
          TextField("30", text: $draft.estimate).multilineTextAlignment(.trailing).frame(width: 54)
            .accessibilityLabel("Estimate in minutes")
          Text("min").foregroundStyle(.secondary)
        }
        if draft.validEstimate == nil {
          Text("Use whole minutes, for example 45.").font(.system(size: 11))
            .foregroundStyle(KP.urgent).frame(maxWidth: .infinity, alignment: .leading)
        }
      }.padding(.vertical, 10).modifier(PopoverCard())
      if let date = task?.completed {
        Text("Done " + date.formatted(date: .abbreviated, time: .shortened))
          .foregroundStyle(.secondary)
      }
      if reminder != nil {
        Text("Title and deadline come from Apple Reminders. Change them there.")
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      HStack {
        if let task {
          Button("Delete", role: .destructive) { editor.delete(task, in: store) }
            .keyboardShortcut("d").help("Delete task (⌘D)")
          Spacer()
          Button(ticked ? "Reopen" : "Complete") {
            editor.close(in: store)
            withAnimation(KP.motion(.smooth(duration: 0.35))) { store.toggleDone(task) }
          }
          if !task.done {
            Button("Start focus") {
              editor.close(in: store)
              if let task = store.task(task.id) { store.start(task) }
              store.screen = .focus
            }.buttonStyle(FocusButtonStyle())
          }
        } else {
          Button("Cancel") { editor.close(in: store, save: false) }
            .keyboardShortcut("d").help("Drop this task (⌘D)")
          Spacer()
          Button("Add task") { editor.close(in: store) }.disabled(draft.name.isEmpty)
            .buttonStyle(FocusButtonStyle())
        }
      }
    }.font(.system(size: 13)).padding(14).frame(width: 320)
      #if os(macOS)
        .onExitCommand { editor.escape(in: store) }
      #endif
      .onChange(of: editor.openings) {
        if editor.anchor == place, let current = editor.draft { draft = current }
      }
      .onChange(of: draft) { if editor.draft != nil { editor.draft = draft } }
      .onAppear { if draft.taskID == nil { line = .title } }
      .continuesTitle(draft.taskID == nil ? draft.title : "", $titleSelection, line: line)
  }

  private var projectMenu: some View {
    Menu {
      Button("Inbox") { assign(nil, nil) }
      ProjectChoices(projects: store.activeProjects) { assign($0, $1) }
    } label: {
      let project = store.project(draft.projectID)
      let group = project?.groups.first { $0.id == draft.groupID }
      let detail = (project?.groups.count ?? 0) > 1 ? group.map { ", " + $0.name } ?? "" : ""
      Text((project?.name ?? "Inbox") + detail).lineLimit(1)
    }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: 210, alignment: .trailing)
  }
  private func assign(_ project: UUID?, _ group: UUID?) {
    if draft.projectID != project || draft.groupID != group { draft.parentID = nil }
    draft.projectID = project
    draft.groupID = group
  }
}

/// Everything about when a task is done: its time, its deadline and whether it comes back.
struct WhenFields: View {
  @Environment(Store.self) private var store
  @Binding var draft: TaskDraft
  /// Shows free times to pick from.
  var picking = false
  var body: some View {
    let canRepeat = draft.canRepeat(in: store)
    let reminder = store.task(draft.taskID).flatMap { store.isSyncedReminder($0) ? $0 : nil }
    VStack(alignment: .leading, spacing: 8) {
      ScheduleFields(draft: $draft, picking: picking)
      // The rhythm says when a habit is due.
      if !canRepeat || draft.rhythm == nil {
        Divider()
        HStack {
          if let reminder {
            Text("Deadline")
            Spacer()
            Text(
              reminder.deadline.map {
                $0.formatted(date: .abbreviated, time: .omitted)
                  + (store.dueTime(reminder).map { ", " + $0 } ?? "")
              } ?? "None")
          } else {
            Toggle("Deadline", isOn: $draft.due)
            Spacer()
            if draft.due {
              DatePicker("Deadline", selection: $draft.deadline, displayedComponents: .date)
                .labelsHidden()
            }
          }
        }.frame(minHeight: 22)
      }
      if canRepeat {
        Divider()
        RepeatFields(draft: $draft)
      }
    }
  }
}
/// When a task is planned, or a button to plan it.
struct ScheduleFields: View {
  @Environment(Store.self) private var store
  @Binding var draft: TaskDraft
  /// Shows free times to pick from.
  @State var picking = false
  /// The day whose times are shown. The others stay closed.
  @State private var section: TimeSection.Day?
  var body: some View {
    if draft.scheduled {
      HStack {
        DatePicker("Date", selection: $draft.start, displayedComponents: .date).labelsHidden()
        Spacer()
        Button {
          draft.scheduled = false
        } label: {
          Image(systemName: "xmark")
        }.buttonStyle(.plain).foregroundStyle(.secondary).help("Remove time")
          .accessibilityLabel("Remove time")
      }
      HStack(spacing: 6) {
        DatePicker("Start", selection: $draft.start, displayedComponents: .hourAndMinute)
          .labelsHidden()
        Text("–")
        DatePicker(
          "End",
          selection: Binding(
            get: { draft.end }, set: { draft.setEnd($0, calendar: store.calendar) }),
          displayedComponents: .hourAndMinute
        ).labelsHidden()
        Spacer()
        Text(KP.duration(draft.length)).foregroundStyle(.secondary)
      }
    } else {
      Button {
        withAnimation(KP.motion(.smooth(duration: 0.2))) { picking.toggle() }
      } label: {
        HStack {
          Label("Add time", systemImage: "clock")
          Spacer()
          Image(systemName: picking ? "chevron.up" : "chevron.down").font(.system(size: 11))
            .foregroundStyle(.secondary)
        }.contentShape(Rectangle())
      }.buttonStyle(.plain)
      if picking { options }
    }
  }

  private var options: some View {
    let minutes = draft.validEstimate ?? 30
    let sections = store.timeOptions(
      minutes, project: draft.projectID, group: draft.groupID, except: draft.taskID)
    // Today, unless it is full already.
    let open = section ?? sections.first { !$0.options.isEmpty }?.id
    return VStack(alignment: .leading, spacing: 4) {
      ForEach(sections) { section in
        let isOpen = section.id == open && !section.options.isEmpty
        Button {
          withAnimation(KP.motion(.smooth(duration: 0.2))) { self.section = section.id }
        } label: {
          HStack(spacing: 6) {
            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
              .rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 12)
            Text(section.id.rawValue).fontWeight(.medium)
            Spacer(minLength: 4)
            if section.options.isEmpty { Text("No free time") }
          }.foregroundStyle(isOpen ? .primary : .secondary).frame(height: 26)
            .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(section.options.isEmpty)
          .accessibilityAddTraits(isOpen ? .isSelected : [])
        if isOpen {
          ForEach(section.options, id: \.self) { option in
            let end = option.start.addingTimeInterval(Double(minutes) * 60)
            TimeOptionButton(
              title: KP.time(option.start) + "–" + KP.time(end),
              day: section.id == .later ? store.dayName(option.start) : nil, block: option.block
            ) { plan(option.start, minutes) }
          }
        }
      }
      TimeOptionButton(title: "Other time…") {
        let free = store.isFree(draft.start, minutes, except: draft.taskID)
        plan(free ? draft.start : store.freeSlot(minutes, except: draft.taskID), minutes)
      }.padding(.top, 4)
    }
  }
  private func plan(_ start: Date, _ minutes: Int) {
    draft.length = minutes
    draft.start = start
    draft.scheduled = true
    picking = false
  }
}

private struct TimeOptionButton: View {
  let title: String
  var day: String?
  var block: String?
  let action: () -> Void
  @State private var hovering = false
  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        if let day {
          Text(day)
          Spacer(minLength: 4)
        }
        if let block { Text(block).foregroundStyle(.secondary) }
        Text(title).monospacedDigit().layoutPriority(1)
        if day == nil { Spacer(minLength: 0) }
      }.lineLimit(1).padding(.horizontal, 9).frame(height: 26)
        .background(
          .quaternary.opacity(hovering ? 1 : 0.5), in: RoundedRectangle(cornerRadius: 6)
        ).contentShape(Rectangle())
    }.buttonStyle(.plain).onHover { hovering = $0 }
      .help(block.map { "In the time set aside for " + $0 } ?? "")
  }
}

/// An event that cannot be changed here, because it has guests or its calendar is read-only.
struct EventPopover: View {
  @Environment(Store.self) var store
  let event: Appointment
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        Capsule().fill(store.color(event).ink).frame(width: 4)
        Text(event.title).font(.system(size: 17, weight: .semibold)).textSelection(.enabled)
          .padding(.vertical, 10)
        Spacer(minLength: 0)
      }.fixedSize(horizontal: false, vertical: true).modifier(PopoverCard())
      VStack(alignment: .leading, spacing: 6) {
        Text(event.start.formatted(date: .long, time: .omitted))
        Text(
          event.allDay ? "All day" : KP.time(event.start) + " – " + KP.time(event.end))
        if event.isFree, !event.allDay {
          Text("Marked as free, so its time can be planned").foregroundStyle(.secondary)
        }
        if !event.allDay, store.leaveTime(event) < event.start {
          Text("Leave at " + KP.time(store.leaveTime(event))).foregroundStyle(KP.focus)
        }
        if let repeats = event.details?.repeats { Text(repeats.name).foregroundStyle(.secondary) }
      }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10)
        .modifier(PopoverCard())
      if let call = event.call { CallButton(url: call) }
      if event.details?.location != nil || event.details?.notes != nil {
        VStack(alignment: .leading, spacing: 6) {
          if let location = event.details?.location { Text(location).lineLimit(3) }
          if let notes = event.details?.notes {
            Text(notes).foregroundStyle(.secondary).lineLimit(8)
          }
        }.textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          .padding(.vertical, 10).modifier(PopoverCard())
      }
      if event.externalID != nil {
        Text(
          "From \(store.source(event.calendarID).map { "“\($0.title)” in " } ?? "")Apple Calendar. "
            + (event.details?.hasGuests == true
              ? "It has guests, so change it or reply there." : "It cannot be changed here.")
        )
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        #if os(macOS)
          Button("Open Apple Calendar") {
            guard
              let app = NSWorkspace.shared.urlForApplication(
                withBundleIdentifier: "com.apple.iCal")
            else { return }
            NSWorkspace.shared.openApplication(at: app, configuration: .init())
          }
        #endif
      }
    }.font(.system(size: 13)).padding(14).frame(width: 300)
  }
}

/// Stays readable when the window is inactive, unlike the system's prominent style.
struct FocusButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.fontWeight(.medium).foregroundStyle(.black)
      .padding(.horizontal, 10).frame(height: 22)
      .background(KP.focus, in: RoundedRectangle(cornerRadius: 6))
      .opacity(enabled ? configuration.isPressed ? 0.75 : 1 : 0.4)
  }
}

struct PopoverCard: ViewModifier {
  func body(content: Content) -> some View {
    content.padding(.horizontal, 12).frame(maxWidth: .infinity, alignment: .leading)
      .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
  }
}
