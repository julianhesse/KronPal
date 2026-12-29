import SwiftUI

/// The open popover for tracked time.
@Observable final class TimeEditor {
  enum Anchor: Hashable {
    case slice(TimeSlice.ID)
    case button
  }
  var draft: TimeDraft?
  private(set) var anchor: Anchor?
  /// Closed with a mistake in them, by entry. New time has no entry. Shown again when reopened.
  private var unsaved: [UUID?: TimeDraft] = [:]

  func open(_ slice: TimeSlice, in store: Store) {
    open(TimeDraft(slice.entry), at: .slice(slice.id), in: store)
  }
  func openNew(in store: Store) {
    open(TimeDraft(now: store.now, calendar: store.calendar), at: .button, in: store)
  }
  private func open(_ fresh: TimeDraft, at place: Anchor, in store: Store) {
    close(in: store)
    let kept = unsaved.removeValue(forKey: fresh.original?.id)
    // Undo may have changed the entry since. Then the old draft no longer fits.
    draft = kept?.original == fresh.original ? kept ?? fresh : fresh
    anchor = place
  }
  func close(in store: Store, save: Bool = true) {
    guard let old = draft else { return }
    draft = nil
    anchor = nil
    if save, old.changed, !store.saveTime(old) { unsaved[old.original?.id] = old }
  }
  func isUnsaved(_ id: UUID?) -> Bool { unsaved[id] != nil }
}

struct FocusHistory: View {
  @Environment(Store.self) private var store
  @Environment(TimeEditor.self) private var editor

  var body: some View {
    let days = store.timeDays
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("Tracked time")
        Spacer()
        if editor.isUnsaved(nil) {
          Text("Not added yet").font(.system(size: 12)).foregroundStyle(KP.warning)
        }
        Button {
          editor.openNew(in: store)
        } label: {
          Image(systemName: "plus").frame(width: 24, height: 24).contentShape(Rectangle())
        }.buttonStyle(.plain).help("Add time").accessibilityLabel("Add time")
          .timePopover(.button)
      }.padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 8)
      if days.isEmpty {
        Text("Time you focus on tasks shows up here. You can also add it yourself.")
          .font(.system(size: 13)).foregroundStyle(KP.secondary).padding(.horizontal, 20)
        Spacer()
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 20) {
            ForEach(days) { day in
              VStack(alignment: .leading, spacing: 6) {
                HStack {
                  Text(store.trackedDayName(day.day))
                  Spacer()
                  Text(KP.tracked(day.seconds)).monospacedDigit()
                }.font(.system(size: 13)).foregroundStyle(KP.secondary)
                  .accessibilityElement(children: .combine)
                if let live = day.live { TimeRow(slice: live, live: true) }
                ForEach(day.slices) { slice in
                  Button {
                    editor.open(slice, in: store)
                  } label: {
                    TimeRow(slice: slice, unsaved: editor.isUnsaved(slice.entry.id))
                  }.buttonStyle(.plain).timePopover(.slice(slice.id))
                }
              }
            }
          }.padding(.horizontal, 20).padding(.bottom, 24)
        }
      }
    }.font(.system(size: 15)).frame(maxHeight: .infinity, alignment: .top)
  }
}

private struct TimeRow: View {
  @Environment(Store.self) private var store
  let slice: TimeSlice
  var live = false
  var unsaved = false

  var body: some View {
    let task = store.task(slice.entry.taskID)
    let hue = task.map { store.color($0) } ?? Tone(ink: KP.secondary, tint: KP.raised)
    let title = task?.title ?? "Deleted task"
    HStack(spacing: 10) {
      VStack(alignment: .leading, spacing: 0) {
        Text(title)
        Text(unsaved ? "Not saved, click to fix" : detail(task)).font(.system(size: 12))
          .foregroundStyle(unsaved ? KP.warning : hue.ink)
      }
      Spacer(minLength: 2)
      if live { Image(systemName: "timer").font(.system(size: 12)) }
      Text(KP.tracked(slice.seconds)).monospacedDigit()
    }.lineLimit(1).font(.system(size: 14)).padding(.horizontal, 11).frame(height: 47)
      .foregroundStyle(hue.ink).background(hue.tint, in: RoundedRectangle(cornerRadius: 10))
      .contentShape(Rectangle())
      .help(live ? "Pause the timer to edit this time" : title)
      .accessibilityElement(children: .combine)
  }

  private func detail(_ task: WorkItem?) -> String {
    guard let start = slice.start, let end = slice.end else {
      return task.map { store.project($0.projectID)?.name ?? "Inbox" } ?? "Time of day unknown"
    }
    return KP.time(start) + "–" + (live && slice.day == store.today ? "now" : KP.time(end))
  }
}

private struct TimePopoverAnchor: ViewModifier {
  @Environment(Store.self) private var store
  @Environment(TimeEditor.self) private var editor
  let place: TimeEditor.Anchor
  func body(content: Content) -> some View {
    content.popover(
      isPresented: Binding(
        get: { editor.anchor == place },
        set: { if !$0 && editor.anchor == place { editor.close(in: store) } }), arrowEdge: .leading
    ) {
      if editor.draft != nil {
        TimePopover().environment(store).environment(editor)
      }
    }
  }
}
extension View {
  fileprivate func timePopover(_ place: TimeEditor.Anchor) -> some View {
    modifier(TimePopoverAnchor(place: place))
  }
}

struct TimePopover: View {
  @Environment(Store.self) private var store
  @Environment(TimeEditor.self) private var editor
  /// Nil until the user decides. New time starts with the search open.
  @State private var searching: Bool?
  /// Stays readable while the popover fades out after the draft is gone.
  @State private var last: TimeDraft?

  var body: some View {
    if let draft = editor.draft ?? last {
      let choosing = searching ?? (draft.taskID == nil)
      VStack(alignment: .leading, spacing: 10) {
        taskField(draft, choosing).padding(.vertical, 10).modifier(PopoverCard())
        VStack(spacing: 8) { timeFields(draft) }.padding(.vertical, 10).modifier(PopoverCard())
        notice(draft)
        HStack {
          if let original = draft.original {
            Button("Delete", role: .destructive) {
              editor.close(in: store, save: false)
              store.deleteTime(original.id)
            }
          }
          Spacer()
          Button("Cancel") { editor.close(in: store, save: false) }
            .keyboardShortcut(.cancelAction)
          Button(draft.original == nil ? "Add time" : "Save") { editor.close(in: store) }
            .buttonStyle(FocusButtonStyle())
            // While searching, Return picks the task instead.
            .keyboardShortcut(choosing ? nil : KeyboardShortcut.defaultAction)
            .disabled(draft.problem(in: store) != nil)
        }
      }.font(.system(size: 13)).padding(14).frame(width: 320)
        .onChange(of: editor.draft, initial: true) { if let new = editor.draft { last = new } }
    }
  }

  @ViewBuilder private func taskField(_ draft: TimeDraft, _ choosing: Bool) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Button {
        searching = !choosing
      } label: {
        HStack(spacing: 10) {
          let task = store.task(draft.taskID)
          Capsule().fill(task.map { store.color($0).ink } ?? KP.control).frame(width: 4, height: 32)
          VStack(alignment: .leading, spacing: 1) {
            Text(task?.title ?? (draft.taskID == nil ? "Choose a task" : "Deleted task"))
              .font(.system(size: 15, weight: .semibold))
            if let task {
              Text(store.project(task.projectID)?.name ?? "Inbox").font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
          }.lineLimit(1)
          Spacer(minLength: 0)
          Image(systemName: choosing ? "chevron.up" : "chevron.down").foregroundStyle(.secondary)
        }.contentShape(Rectangle())
      }.buttonStyle(.plain).help("Choose a task")
      if choosing {
        TaskFinder(selection: draft.taskID, opensWithPopover: searching == nil) {
          editor.draft?.taskID = $0
          searching = false
        }
      }
    }
  }

  @ViewBuilder private func timeFields(_ draft: TimeDraft) -> some View {
    let start = Binding(
      get: { draft.start }, set: { editor.draft?.setStart($0, calendar: store.calendar) })
    if draft.timed {
      row("Start") { DatePicker("Start", selection: start).labelsHidden() }
      row("End") {
        DatePicker(
          "End",
          selection: Binding(
            get: { draft.end }, set: { editor.draft?.setEnd($0, calendar: store.calendar) })
        ).labelsHidden()
      }
      Divider()
      row("Duration") {
        Text(draft.end > draft.start ? KP.tracked(draft.seconds) : "–").foregroundStyle(.secondary)
      }
    } else {
      row("Date") {
        DatePicker("Date", selection: start, displayedComponents: .date).labelsHidden()
      }
      row("Duration") {
        TextField(
          "45", text: Binding(get: { draft.minutes }, set: { editor.draft?.minutes = $0 })
        ).multilineTextAlignment(.trailing).frame(width: 54).accessibilityLabel(
          "Duration in minutes")
        Text("min").foregroundStyle(.secondary)
      }
    }
  }
  private func row(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
    HStack {
      Text(title)
      Spacer()
      content()
    }
  }

  @ViewBuilder private func notice(_ draft: TimeDraft) -> some View {
    if let problem = draft.problem(in: store) {
      Text(problem).font(.system(size: 11)).foregroundStyle(
        draft.changed ? KP.urgent : KP.secondary)
    } else if let other = store.overlap(draft) {
      Text("Overlaps with “\(store.task(other.taskID)?.title ?? "Deleted task")”.")
        .font(.system(size: 11)).foregroundStyle(KP.warning).lineLimit(2)
    }
  }
}

/// Finds a task by name or project. Done ones are included, as forgotten time is often for those.
private struct TaskFinder: View {
  @Environment(Store.self) private var store
  let selection: UUID?
  /// Then the popover focuses the field itself. Asking for it as well can leave it without focus.
  let opensWithPopover: Bool
  let pick: (UUID) -> Void
  @State private var query = ""
  @FocusState private var writing: Bool

  var body: some View {
    let tasks = store.findTasks(query)
    let archive = store.data.archive
    VStack(alignment: .leading, spacing: 6) {
      TextField("Search tasks", text: $query).focused($writing)
        .onAppear { if !opensWithPopover { writing = true } }
        .onSubmit { if let first = tasks.first { pick(first.id) } }
      if tasks.isEmpty { Text("No tasks found").foregroundStyle(.secondary) }
      MarginScroll(margin: 12) {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(tasks) { task in
            Button {
              pick(task.id)
            } label: {
              HStack(spacing: 8) {
                Circle().fill(store.color(task).ink).frame(width: 7, height: 7)
                Text(task.title).foregroundStyle(task.done ? .secondary : .primary)
                Spacer(minLength: 0)
                if archive.contains(task) {
                  Image(systemName: "archivebox").foregroundStyle(.secondary)
                    .accessibilityLabel("Archived")
                }
                if task.id == selection { Image(systemName: "checkmark") }
              }.lineLimit(1).frame(height: 24).contentShape(Rectangle())
            }.buttonStyle(.plain).help(
              task.title + " · " + (store.project(task.projectID)?.name ?? "Inbox"))
          }
        }
      }.frame(height: min(144, CGFloat(tasks.count) * 24))
    }
  }
}

extension KP {
  /// Rounded down like the timer, but time under a minute is not shown as nothing.
  static func tracked(_ seconds: Double) -> String {
    seconds > 0 && seconds < 60 ? "<1m" : duration(Int(seconds / 60))
  }
}
extension Store {
  func trackedDayName(_ date: Date) -> String {
    if date == today { return "Today" }
    if date == day(-1) { return "Yesterday" }
    let style = Date.FormatStyle.dateTime.weekday(.wide).month().day()
    let sameYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
    return date.formatted(sameYear ? style : style.year())
  }
  /// Recently used tasks first. All words have to appear in the title or project.
  func findTasks(_ query: String) -> [WorkItem] {
    let words = query.split(separator: " ")
    let names = Dictionary(
      data.projects.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    let found = data.tasks.filter { task in
      let text = task.title + " " + (task.projectID.flatMap { names[$0] } ?? "Inbox")
      return words.allSatisfy { text.localizedCaseInsensitiveContains($0) }
    }
    return Array(found.sorted { $0.touched > $1.touched }.prefix(100))
  }
}
