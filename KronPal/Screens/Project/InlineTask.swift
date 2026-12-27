import SwiftUI

/// The task whose title is being typed right in the outline.
struct InlineEdit: Equatable {
  /// The little editors behind the action buttons.
  enum Detail: Hashable { case time, deadline, habit, notes }
  let id: UUID
  var title: String
  var detail: Detail?
  /// What the open little editor has changed so far.
  var draft: TaskDraft?
  /// Where the cursor goes when the field appears again elsewhere, for example after indenting.
  var caret: NSRange?
  var name: String {
    title.components(separatedBy: .newlines).joined(separator: " ")
      .trimmingCharacters(in: .whitespaces)
  }
}
extension TaskDraft {
  /// For one of the little editors. Opening the deadline or the rhythm sets one.
  init(_ task: WorkItem, detail: InlineEdit.Detail, store: Store) {
    self.init(task, store: store)
    if detail == .deadline { due = true }
    if detail == .habit, rhythm == nil { rhythm = .standard }
  }
}
/// What a key does while a title is being edited.
enum InlineCommand {
  case next, indent, outdent, cancel, erase, up, down
}

extension Store {
  /// Adds an untitled task to type into. Until it is finished it is neither saved nor undoable.
  func beginDraft(in project: UUID, at mark: DropMark) -> UUID {
    finishDraft("")
    return quietly {
      let item = WorkItem(
        title: "", projectID: project, groupID: self.project(project)?.groups.first?.id,
        touched: clock.read())
      draftID = item.id
      data.tasks.append(item)
      place(item.id, at: mark)
      return item.id
    }
  }
  /// Neither a save nor an undo step can rely on a draft still being there later.
  func withoutDraft(_ all: [WorkItem]) -> [WorkItem] {
    guard let id = draftID else { return all }
    var tasks = all.filter { $0.parentID != id }
    guard let i = tasks.firstIndex(where: { $0.id == id }) else { return all }
    // Its children take its place, even if a move put them at the end of the list.
    var lifted = all.filter { $0.parentID == id }
    let parent = tasks[i].parentID.flatMap { parent in all.first { $0.id == parent }?.id }
    for j in lifted.indices { lifted[j].parentID = parent }
    tasks.replaceSubrange(i...i, with: lifted)
    return tasks
  }
  func withoutDraft(_ journal: Journal) -> Journal {
    guard let id = draftID else { return journal }
    var copy = journal
    copy.tasks = withoutDraft(journal.tasks)
    copy.habits.removeAll { $0.taskID == id }
    copy.habitLog.removeAll { $0.taskID == id }
    return copy
  }
  /// Keeps the new task under this name, as one step to undo. Without a name it disappears.
  @discardableResult func finishDraft(_ title: String) -> Bool {
    guard let id = draftID else { return false }
    // Its title can be erased after notes were written.
    let title = title.isEmpty ? WorkItem.fallbackTitle(notes: task(id)?.notes ?? "") : title
    guard !title.isEmpty, let i = data.tasks.firstIndex(where: { $0.id == id }) else {
      let rest = withoutDraft(data)
      draftID = nil
      data = rest
      return false
    }
    var item = data.tasks[i]
    item.title = title
    // Undo may have removed the task it was indented under.
    if let parent = item.parentID, task(parent) == nil { item.parentID = nil }
    undoable("New Task") {
      draftID = nil
      data.tasks[i] = item
    }
    return true
  }
  /// Changes to a task that is still being typed belong to its creation.
  func change<T>(_ id: UUID, _ action: () -> T) -> T {
    id == draftID ? quietly(action) : action()
  }
  private func quietly<T>(_ action: () -> T) -> T {
    let recording = history.recording
    history.recording = true
    defer { history.recording = recording }
    return action()
  }
}

extension ProjectDetail {
  /// Starts typing in the title of a task.
  func edit(_ task: WorkItem) {
    guard inline?.id != task.id else { return }
    if store.isSyncedReminder(task) { return details(task) }
    endEditing()
    inline = InlineEdit(id: task.id, title: task.title)
    selected = task.id
    searchFocus = false
  }
  /// Saves the title, or drops it. A new task without a title goes away.
  func endEditing(keep: Bool = true) {
    closeDetail()
    guard let edit = inline else { return }
    let rows = visibleRows
    inline = nil
    let title = keep ? edit.name : ""
    if edit.id == store.draftID {
      if !store.finishDraft(title), selected == edit.id {
        // The row above takes over, so the keyboard keeps working from here.
        selected = rows.firstIndex(of: edit.id).flatMap { $0 > 0 ? rows[$0 - 1] : nil }
      }
    } else if !title.isEmpty, let task = store.task(edit.id), task.title != title {
      store.rename(task, title)
    }
  }
  func openDetail(_ detail: InlineEdit.Detail) {
    guard let task = store.task(inline?.id) else { return }
    inline?.draft = TaskDraft(task, detail: detail, store: store)
    inline?.detail = detail
  }
  func closeDetail(save: Bool = true) {
    guard let edit = inline, let draft = edit.draft else { return }
    inline?.detail = nil
    inline?.draft = nil
    if save { store.change(edit.id) { _ = draft.save(in: store) } }
  }
  /// Opens an empty row to type a new task into.
  func add(at mark: DropMark) {
    endEditing()
    query = ""
    searching = false
    let id = store.beginDraft(in: project.id, at: mark)
    var next = store.task(id)
    if let group = next?.groupID { folded.remove(group) }
    while let parent = store.task(next?.parentID) {
      folded.remove(parent.id)
      next = parent
    }
    inline = InlineEdit(id: id, title: "")
    selected = id
  }
  func add(to group: UUID) { add(at: DropMark(item: .group(group), edge: nil)) }
  /// Below the selected task, otherwise at the end of the first group.
  func addTask() {
    endEditing()
    if let task = store.task(selected), visibleRows.contains(task.id) {
      add(at: below(task))
    } else if let group = project.groups.first {
      add(to: group.id)
    } else {
      edit(.group(nil))
    }
  }
  /// The line right below a task. When its subtasks are shown, that is the first of them.
  private func below(_ task: WorkItem) -> DropMark {
    if !folded.contains(task.id), let first = split(store.children(task.id)).rest.first {
      return DropMark(item: .task(first.id), edge: .top)
    }
    return DropMark(item: .task(task.id), edge: .bottom)
  }
  func perform(_ command: InlineCommand, caret: NSRange?) {
    guard let edit = inline, let task = store.task(edit.id) else { return }
    let isNew = task.id == store.draftID
    switch command {
    case .next:
      endEditing()
      if !edit.name.isEmpty { add(at: below(task)) }
    case .indent, .outdent:
      inline?.caret = caret
      store.change(task.id) { move(task, out: command == .outdent) }
    // Drops what was changed about a task, but keeps a new one that has a name.
    case .cancel: endEditing(keep: isNew)
    case .erase:
      guard isNew else { return }
      endEditing(keep: false)
      if let above = store.task(selected) { self.edit(above) }
    case .up, .down:
      let rows = visibleRows
      guard let i = rows.firstIndex(of: task.id) else { return }
      let target = i + (command == .up ? -1 : 1)
      guard rows.indices.contains(target), let next = store.task(rows[target]) else { return }
      self.edit(next)
    }
  }
  func inlineRow(_ task: WorkItem) -> some View {
    InlineTaskRow(
      task: task,
      edit: Binding(
        get: { inline ?? InlineEdit(id: task.id, title: task.title) },
        // A field on its way out must not write into the next one.
        set: { if inline?.id == task.id { inline = $0 } }),
      perform: { command, caret in
        if inline?.id == task.id { perform(command, caret: caret) }
      },
      open: openDetail,
      close: { if inline?.id == task.id { closeDetail(save: $0) } },
      end: {
        guard inline?.id == task.id else { return }
        endEditing()
        if selected == task.id { selected = nil }
      },
      showDetails: {
        endEditing()
        if let task = store.task(task.id) { details(task) }
      })
  }
}

/// A task while its title is edited, with buttons for everything else.
private struct InlineTaskRow: View {
  @Environment(Store.self) private var store
  let task: WorkItem
  @Binding var edit: InlineEdit
  let perform: (InlineCommand, NSRange?) -> Void
  let open: (InlineEdit.Detail) -> Void
  let close: (_ save: Bool) -> Void
  let end: () -> Void
  let showDetails: () -> Void

  private var isNew: Bool { task.id == store.draftID }
  private var hue: Tone { store.color(task) }

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Button {
        end()
        store.toggleDone(task)
      } label: {
        DoneMark(done: store.ticked(task), color: hue.ink, part: store.stepCount(of: task)?.part)
      }.buttonStyle(PressStyle()).disabled(isNew).help(store.ticked(task) ? "Reopen" : "Complete")
        .accessibilityLabel((store.ticked(task) ? "Reopen " : "Complete ") + task.title)
      VStack(alignment: .leading, spacing: 8) {
        title.frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
        ViewThatFits(in: .horizontal) {
          TaskChips(
            task: task, labels: true, edit: $edit, open: open, close: close, end: end)
          TaskChips(
            task: task, labels: false, edit: $edit, open: open, close: close, end: end)
        }
      }
      Button(action: showDetails) {
        Image(systemName: "info.circle").font(.system(size: 16)).contentShape(Rectangle())
      }.buttonStyle(.plain).disabled(edit.name.isEmpty).help("All details")
        .accessibilityLabel("All details")
    }.font(.system(size: 14)).foregroundStyle(hue.ink)
      .padding(.horizontal, 11).padding(.top, 7).padding(.bottom, 9)
      .background(hue.tint, in: RoundedRectangle(cornerRadius: 10))
      .overlay {
        RoundedRectangle(cornerRadius: 10).stroke(hue.ink).allowsHitTesting(false)
      }
      #if os(macOS)
        .background(ClickAway(paused: edit.detail != nil, action: end))
      #endif
  }

  @ViewBuilder private var title: some View {
    #if os(macOS)
      InlineTitleField(
        task: task.id, text: $edit.title, caret: $edit.caret, color: NSColor(hue.ink), paused: edit.detail != nil,
        perform: perform, end: end)
    #else
      TextField("New task", text: $edit.title).textFieldStyle(.plain)
        .onSubmit { perform(.next, nil) }
    #endif
  }
}

/// A selected task, with the same buttons as while its title is edited.
struct SelectedTaskRow<Options: View>: View {
  @Environment(Store.self) private var store
  let task: WorkItem
  /// Time left, once some was spent.
  let trailing: String?
  let edit: () -> Void
  let deselect: () -> Void
  let showDetails: () -> Void
  @ViewBuilder let options: Options
  /// Only holds what the little editors change.
  @State private var state: InlineEdit

  init(
    task: WorkItem, trailing: String?, edit: @escaping () -> Void,
    deselect: @escaping () -> Void, showDetails: @escaping () -> Void,
    @ViewBuilder options: () -> Options
  ) {
    self.task = task
    self.trailing = trailing
    self.edit = edit
    self.deselect = deselect
    self.showDetails = showDetails
    self.options = options()
    _state = State(initialValue: InlineEdit(id: task.id, title: task.title))
  }

  var body: some View {
    let count = store.stepCount(of: task)
    let ticked = store.ticked(task)
    let hue = store.color(task)
    HStack(alignment: .top, spacing: 10) {
      Button {
        store.toggleDone(task)
      } label: {
        DoneMark(done: ticked, color: hue.ink, part: count?.part)
      }.buttonStyle(PressStyle()).help(ticked ? "Reopen" : "Complete")
        .accessibilityLabel((ticked ? "Reopen " : "Complete ") + task.title)
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 6) {
          if task.important { ImportantMark() }
          Text(task.title).lineLimit(1).layoutPriority(1)
          TaskMarks(task: task)
        }
          .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
        ViewThatFits(in: .horizontal) {
          chips(labels: true)
          chips(labels: false)
        }
      }
      if let trailing { Text(trailing).fixedSize() }
      options
      Button(action: showDetails) {
        Image(systemName: "info.circle").font(.system(size: 16)).contentShape(Rectangle())
      }.buttonStyle(.plain).help("All details").accessibilityLabel("All details")
    }.font(.system(size: 14)).foregroundStyle(hue.ink)
      .padding(.horizontal, 11).padding(.top, 7).padding(.bottom, 9)
      .background(hue.tint, in: RoundedRectangle(cornerRadius: 10))
      .finishesEditing(isDetail: true) { close(save: true) }
      #if os(macOS)
        .background(
          ClickAway(paused: state.detail != nil, action: deselect, doubleClick: edit))
      #endif
  }

  private func chips(labels: Bool) -> some View {
    TaskChips(
      task: task, labels: labels, edit: $state,
      open: { detail in
        state.draft = TaskDraft(task, detail: detail, store: store)
        state.detail = detail
      }, close: close, end: {})
  }
  private func close(save: Bool) {
    guard let draft = state.draft else { return }
    state.detail = nil
    state.draft = nil
    if save { draft.save(in: store) }
  }
}

/// Buttons to plan, estimate, move and start a task.
private struct TaskChips: View {
  @Environment(Store.self) private var store
  let task: WorkItem
  let labels: Bool
  @Binding var edit: InlineEdit
  let open: (InlineEdit.Detail) -> Void
  let close: (_ save: Bool) -> Void
  let end: () -> Void

  var body: some View {
    HStack(spacing: 6) {
      Button {
        open(.time)
      } label: {
        chip("calendar", labels ? task.start.map(store.sessionLabel) ?? "Add time" : nil)
      }.help("Plan a time").accessibilityLabel("Plan a time").popover(isPresented: shows(.time)) {
        detailEditor(.time)
      }
      let habit = store.habit(task)
      if habit == nil {
        Button {
          open(.deadline)
        } label: {
          chip(
            task.deadline == nil ? "flag" : "flag.fill",
            labels ? task.deadline?.formatted(.dateTime.month().day()) ?? "Deadline" : nil)
        }.foregroundStyle(store.overdue(task) ? KP.urgent : store.color(task).ink)
          // Apple Reminders decides about the deadline of its tasks.
          .disabled(store.isSyncedReminder(task)).help("Deadline").accessibilityLabel("Deadline")
          .popover(isPresented: shows(.deadline)) {
            detailEditor(.deadline)
          }
      }
      if store.canRepeat(task) {
        Button {
          open(.habit)
        } label: {
          chip("repeat", labels ? habit.map(store.dueLabel) ?? "Repeat" : nil)
        }.foregroundStyle(
          habit != nil && store.overdue(task) ? KP.urgent : store.color(task).ink
        ).help("Repeat").accessibilityLabel("Repeat").popover(isPresented: shows(.habit)) {
          detailEditor(.habit)
        }
      }
      Menu {
        ForEach([5, 10, 15, 30, 45, 60, 90, 120, 180, 240], id: \.self) { minutes in
          Button(KP.duration(minutes)) { estimate(minutes) }
        }
      } label: {
        chip("timer", labels ? KP.duration(task.estimate) : nil)
      }.help("Estimate").accessibilityLabel("Estimate")
      Menu {
        ProjectChoices(projects: store.data.projects) { project, group in
          end()
          store.file(task, projectID: project, groupID: group)
        }
      } label: {
        chip("folder", nil)
      }.disabled(edit.name.isEmpty).help("Move to").accessibilityLabel("Move to")
      if !task.done {
        Button {
          end()
          if let task = store.task(task.id) { store.focus(on: task) }
        } label: {
          chip("play.fill", nil)
        }.disabled(edit.name.isEmpty).help("Start focus").accessibilityLabel("Start focus")
      }
      Button {
        open(.notes)
      } label: {
        chip(task.notes.isEmpty && task.tags.isEmpty ? "tag" : "tag.fill", nil)
      }.disabled(edit.name.isEmpty).help("Notes and tags").accessibilityLabel("Notes and tags")
        .popover(isPresented: shows(.notes)) { detailEditor(.notes) }
    }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
  }
  private func chip(_ icon: String, _ label: String?) -> some View {
    HStack(spacing: 5) {
      Image(systemName: icon)
      if let label { Text(label) }
    }.font(.system(size: 12, weight: .medium)).lineLimit(1).padding(.horizontal, 10)
      .frame(height: 24).background(.white.opacity(0.09), in: Capsule()).contentShape(Capsule())
  }
  private func shows(_ detail: InlineEdit.Detail) -> Binding<Bool> {
    Binding(
      get: { edit.detail == detail }, set: { if !$0, edit.detail == detail { close(true) } })
  }
  private func detailEditor(_ detail: InlineEdit.Detail) -> some View {
    InlineDetailEditor(
      detail: detail,
      draft: Binding(
        get: { edit.draft ?? TaskDraft(task, store: store) },
        set: { if edit.draft != nil { edit.draft = $0 } }), close: close
    ).environment(store)
  }
  private func estimate(_ minutes: Int) {
    store.change(task.id) {
      store.undoable("Edit") { store.update(task.id) { $0.estimate = minutes } }
    }
  }
}

/// Sets the time or the deadline.
private struct InlineDetailEditor: View {
  let detail: InlineEdit.Detail
  @Binding var draft: TaskDraft
  let close: (_ save: Bool) -> Void
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      switch detail {
      case .time: ScheduleFields(draft: $draft, picking: true)
      case .habit: RepeatFields(draft: $draft)
      case .notes:
        HStack {
          Text("Important")
          Spacer()
          ImportantButton(important: $draft.important)
        }
        Divider()
        DetailFields(draft: $draft)
      case .deadline:
        HStack {
          DatePicker("Deadline", selection: $draft.deadline, displayedComponents: .date)
          Spacer()
          Button {
            draft.due = false
            close(true)
          } label: {
            Image(systemName: "xmark")
          }.buttonStyle(.plain).foregroundStyle(.secondary).help("Remove deadline")
            .accessibilityLabel("Remove deadline")
        }
      }
    }.font(.system(size: 13)).foregroundStyle(Color.primary).padding(14).frame(width: 280)
      #if os(macOS)
        .onExitCommand { close(false) }
      #endif
  }
}

#if os(macOS)
  final class InlineTitleInput: NSTextField {
    var task: UUID?
    var caret: NSRange?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      focus()
    }
    func focus() {
      guard let window, currentEditor() != nil || window.makeFirstResponder(self) else { return }
      // Focusing selects everything, and the next key would replace the title.
      let length = (stringValue as NSString).length
      let end = NSRange(location: length, length: 0)
      currentEditor()?.selectedRange = caret.flatMap { NSMaxRange($0) <= length ? $0 : nil } ?? end
    }
  }
  /// A plain text field that hands over the keys an outline needs. Being a real AppKit field, it
  /// leaves Return and Tab to input methods while they are composing.
  private struct InlineTitleField: NSViewRepresentable {
    let task: UUID
    @Binding var text: String
    @Binding var caret: NSRange?
    let color: NSColor
    /// A popover has the focus for now. The field takes it back afterwards.
    let paused: Bool
    let perform: (InlineCommand, NSRange?) -> Void
    let end: () -> Void

    final class Coordinator: NSObject, NSTextFieldDelegate {
      var parent: InlineTitleField
      var alive = true
      init(_ parent: InlineTitleField) { self.parent = parent }

      func controlTextDidChange(_ note: Notification) {
        guard let field = note.object as? NSTextField else { return }
        parent.text = field.stringValue
        // The row may be about to move, and typing goes on in its next field.
        if parent.caret != nil { parent.caret = field.currentEditor()?.selectedRange }
      }
      func controlTextDidEndEditing(_ note: Notification) {
        // Also sent when the row moves and its field is replaced. Only a real loss of focus counts.
        Task { @MainActor in if self.alive, !self.parent.paused { self.parent.end() } }
      }
      func control(
        _ control: NSControl, textView: NSTextView, doCommandBy selector: Selector
      ) -> Bool {
        let command: InlineCommand
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): command = .next
        case #selector(NSResponder.insertTab(_:)): command = .indent
        case #selector(NSResponder.insertBacktab(_:)): command = .outdent
        case #selector(NSResponder.cancelOperation(_:)): command = .cancel
        case #selector(NSResponder.moveUp(_:)): command = .up
        case #selector(NSResponder.moveDown(_:)): command = .down
        case #selector(NSResponder.deleteBackward(_:)) where textView.string.isEmpty:
          command = .erase
        default: return false
        }
        parent.perform(command, textView.selectedRange())
        return true
      }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> InlineTitleInput {
      let field = InlineTitleInput()
      field.task = task
      field.stringValue = text
      field.caret = caret
      field.placeholderString = "New task"
      field.isBordered = false
      field.drawsBackground = false
      field.focusRingType = .none
      field.font = .systemFont(ofSize: 14)
      field.textColor = color
      field.cell?.usesSingleLineMode = true
      field.cell?.isScrollable = true
      field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      field.setContentHuggingPriority(.defaultLow, for: .horizontal)
      field.setAccessibilityLabel("Title")
      field.delegate = context.coordinator
      return field
    }
    func updateNSView(_ field: InlineTitleInput, context: Context) {
      let resumes = context.coordinator.parent.paused && !paused
      context.coordinator.parent = self
      field.task = task
      if resumes { Task { @MainActor in field.focus() } }
      if field.stringValue != text { field.stringValue = text }
      if field.textColor != color { field.textColor = color }
    }
    static func dismantleNSView(_ field: InlineTitleInput, coordinator: Coordinator) {
      coordinator.alive = false
    }
  }

  /// Notices clicks elsewhere in the window, which most controls do not turn into a loss of focus.
  private struct ClickAway: NSViewRepresentable {
    /// While a popover is open, a click only closes that.
    let paused: Bool
    let action: () -> Void
    /// Runs when the click that brought up this row turns out to be a double click.
    var doubleClick: (() -> Void)?
    final class Area: NSView {
      var action: () -> Void = {}
      var doubleClick: (() -> Void)?
      private var monitor: Any?
      private var began: TimeInterval = 0
      var paused = false {
        didSet { if oldValue, !paused { resumed = ProcessInfo.processInfo.systemUptime } }
      }
      private var resumed: TimeInterval = 0
      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard window != nil else { return }
        began = ProcessInfo.processInfo.systemUptime
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) {
          [weak self] in self?.filter($0) ?? $0
        }
      }
      private func filter(_ event: NSEvent) -> NSEvent? {
        guard let window, event.window === window else { return event }
        if let doubleClick, event.clickCount == 2,
          event.timestamp - began < NSEvent.doubleClickInterval
        {
          // Rows may have moved since the first click, so it counts wherever it lands.
          if event.type == .leftMouseUp { Task { @MainActor in doubleClick() } }
          return nil
        }
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
          // The end of a double click that opened this row must not press what appeared below it.
          let early = event.timestamp - began < NSEvent.doubleClickInterval
          return early && event.clickCount > 1 ? nil : event
        }
        // After the click has done its work, because closing moves the rows below.
        let closesPopover = paused || ProcessInfo.processInfo.systemUptime - resumed < 0.3
        if event.type == .leftMouseUp, !closesPopover { Task { @MainActor [action] in action() } }
        return event
      }
    }
    func makeNSView(context: Context) -> Area { Area() }
    func updateNSView(_ view: Area, context: Context) {
      view.action = action
      view.doubleClick = doubleClick
      view.paused = paused
    }
  }
#endif
