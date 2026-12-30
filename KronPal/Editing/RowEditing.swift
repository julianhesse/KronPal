import SwiftUI

/// The lines of text a task has.
enum TaskLine { case title, notes, tags }

/// The task that is being typed right in its row.
struct InlineEdit: Equatable {
  /// The task as it was when editing began.
  let original: WorkItem
  var title: String
  var notes: String
  var tags: [String]
  /// A tag that is still being typed.
  var newTag = ""
  /// Where the cursor is.
  var line = TaskLine.title
  /// What the open editor for time, deadline and rhythm has changed so far.
  var draft: TaskDraft?
  /// Where the cursor goes when the field appears again elsewhere, for example after indenting.
  var caret: NSRange?

  init(_ task: WorkItem) {
    original = task
    (title, notes, tags) = (task.title, task.notes, task.tags)
  }
  var id: UUID { original.id }
  var name: String {
    title.components(separatedBy: .newlines).joined(separator: " ")
      .trimmingCharacters(in: .whitespaces)
  }
}
/// What a key does while a task is being edited.
enum InlineCommand {
  case next, line, lineBack, indent, outdent, cancel, erase, up, down
}

extension Store {
  /// Adds an untitled task to type into. Until it is finished it is neither saved nor undoable.
  /// Without a project it goes to the inbox, where a mark is only needed for subtasks.
  func beginDraft(in project: UUID?, at mark: DropMark? = nil) -> UUID {
    finishDraft("")
    return quietly {
      let item = WorkItem(
        title: "", projectID: project, groupID: self.project(project)?.mainGroup?.id,
        touched: clock.read())
      draftID = item.id
      data.tasks.append(item)
      if let mark { place(item.id, at: mark) }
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
      if data.archive.contains(item) {
        let place = openPlace(item.projectID, item.groupID)
        assign(item, projectID: place.project, groupID: place.group)
      }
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
  /// Saves what was typed about a task, as one step to undo.
  func save(_ edit: InlineEdit) {
    var new = edit.original
    // Only if it was typed, as a new line in the old title would look like a change.
    if edit.title != new.title, !edit.name.isEmpty { new.title = edit.name }
    if edit.notes != new.notes {
      new.notes = edit.notes.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let tags = edit.tags + Tag.split(edit.newTag)
    if tags != new.tags { new.tags = known(tags) }
    guard new != edit.original else { return }
    var renamed = edit.original
    renamed.title = new.title
    change(edit.id) {
      undoable(new == renamed ? "Rename" : "Edit") {
        update(edit.id) { $0.apply(from: edit.original, to: new) }
      }
    }
  }
}

/// A screen whose tasks are edited right in their rows.
protocol RowEditing {
  var store: Store { get }
  var inline: InlineEdit? { get nonmutating set }
  var selected: UUID? { get nonmutating set }
  /// Rows in the order they are shown, for the keyboard.
  var visibleRows: [UUID] { get }
  /// The same without tasks that were just ticked off and are about to leave the list.
  var lastingRows: [UUID] { get }
  /// Opens an empty row to type a new task into, near this one.
  func add(below task: WorkItem)
  /// Makes a task a subtask of the one above, or takes it out of its parent.
  func nest(_ task: WorkItem, out: Bool)
  /// Takes the cursor out of other fields.
  func leaveFields()
}

extension RowEditing {
  func leaveFields() {}

  /// Starts typing in a task. Titles of reminders belong to Apple Reminders.
  func edit(_ task: WorkItem) {
    guard inline?.id != task.id else { return }
    endEditing()
    // It may just have been saved.
    guard let task = store.task(task.id) else { return }
    inline = InlineEdit(task)
    if store.isSyncedReminder(task) { inline?.line = .notes }
    selected = task.id
    leaveFields()
  }
  /// Opens an empty row to type into.
  func begin(_ draft: UUID) {
    guard let task = store.task(draft) else { return }
    inline = InlineEdit(task)
    selected = draft
  }
  /// Saves what was typed, or drops it. A new task without a title or notes goes away.
  func endEditing(keep: Bool = true) {
    guard let edit = inline else { return }
    // Only a new task can go away, and finding its row takes a while in a long list.
    let rows = edit.id == store.draftID ? visibleRows : []
    if edit.draft != nil, edit.id != store.draftID {
      // One step to undo, together with the time.
      store.undoable("Edit") {
        endPlanning()
        if keep { store.save(edit) }
      }
    } else {
      endPlanning()
      if keep { store.save(edit) }
    }
    inline = nil
    guard edit.id == store.draftID else { return }
    if !store.finishDraft(keep ? edit.name : ""), selected == edit.id {
      // The row above takes over, so the keyboard keeps working from here.
      selected = rows.firstIndex(of: edit.id).flatMap { $0 > 0 ? rows[$0 - 1] : nil }
    }
  }
  /// Undo and delete could take away a task that is there already, and what is typed with it.
  func endDetails() {
    if let inline, inline.id != store.draftID { endEditing() }
  }
  func endPlanning(save: Bool = true) {
    guard let edit = inline, let draft = edit.draft else { return }
    inline?.draft = nil
    if save { store.change(edit.id) { _ = draft.save(in: store) } }
  }
  func move(_ task: WorkItem, out: Bool) {
    // Tab moves the row being typed. A menu can move a different row.
    if inline?.id != task.id { endEditing() }
    nest(task, out: out)
    selected = task.id
  }
  func remove(_ task: WorkItem) {
    endEditing()
    store.delete(task)
    selected = nil
  }
  /// Deletes a task with the keyboard and selects the next one, or the one above if it was the last.
  func removeWithKey(_ task: WorkItem) {
    // Saving what was typed can sort the list again, so this is the order that was on screen.
    let rows = visibleRows
    let index = rows.firstIndex(of: task.id)
    remove(task)
    guard let index else { return }
    // Subtasks are gone too, and others now hide among the finished tasks or are about to.
    let left = Set(lastingRows)
    selected = rows[index...].first(where: left.contains) ?? rows[..<index].last(where: left.contains)
  }
  /// Menu entries every list has. What else can be done with a task goes between or below them.
  @ViewBuilder func mainActions(
    _ task: WorkItem, details: @escaping () -> Void, addSubtask: @escaping () -> Void
  ) -> some View {
    Button("Edit") { edit(task) }
    Button("All details…", action: details)
    Button("Add subtask", action: addSubtask)
    if !task.done {
      Button("Start focus") {
        endEditing()
        store.focus(on: task)
      }
    }
  }
  func detailActions(_ task: WorkItem) -> some View {
    DetailButtons(task: task) {
      endEditing()
    } copied: {
      selected = $0.id
    }.environment(store)
  }
  func select(_ step: Int) {
    let rows = visibleRows
    guard !rows.isEmpty else { return }
    let index = selected.flatMap(rows.firstIndex(of:))
    selected =
      rows[index.map { min(rows.count - 1, max(0, $0 + step)) } ?? (step > 0 ? 0 : rows.count - 1)]
  }
  /// One click selects, two edit.
  func click(_ task: WorkItem) {
    // While typing, one click is enough to go on in another row. A gesture for two clicks would
    // hold back single ones until it is too late for that.
    #if os(macOS)
      let again = (NSApp.currentEvent?.clickCount ?? 1) > 1
    #else
      let again = selected == task.id
    #endif
    if again || inline != nil { return edit(task) }
    selected = task.id
    leaveFields()
  }
  func perform(_ command: InlineCommand, caret: NSRange?) {
    guard let edit = inline, let task = store.task(edit.id) else { return }
    let isNew = task.id == store.draftID
    let isSynced = store.isSyncedReminder(task)
    switch command {
    case .next:
      endEditing()
      if !edit.name.isEmpty || !edit.notes.isEmpty, let task = store.task(task.id) {
        add(below: task)
      }
    case .line, .lineBack:
      let lines: [TaskLine] = isSynced ? [.notes, .tags] : [.title, .notes, .tags]
      let i = lines.firstIndex(of: edit.line) ?? 0
      inline?.line = lines[(i + (command == .line ? 1 : lines.count - 1)) % lines.count]
    case .indent, .outdent:
      inline?.caret = caret
      store.change(task.id) { move(task, out: command == .outdent) }
    // Notes and tags are left first. From the title, changes to a task are dropped, but a new one
    // that has a name is kept. A reminder has no title to go to, so what was typed is kept too.
    case .cancel:
      if edit.line != .title, !isSynced {
        inline?.line = .title
      } else {
        endEditing(keep: isNew || isSynced)
      }
    case .erase:
      guard isNew, edit.notes.isEmpty, edit.tags.isEmpty else { return }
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
        get: { inline ?? InlineEdit(task) },
        // A field on its way out must not write into the next one.
        set: { if inline?.id == task.id { inline = $0 } }),
      perform: { command, caret in
        if inline?.id == task.id { perform(command, caret: caret) }
      },
      close: { if inline?.id == task.id { endPlanning(save: $0) } },
      end: {
        guard inline?.id == task.id else { return }
        endEditing()
        if selected == task.id { selected = nil }
      })
  }
  #if os(macOS)
    /// Keys for the selected row, while nothing is being typed.
    func press(_ event: NSEvent) -> Bool {
      let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
      if [125, 126].contains(event.keyCode), flags.isEmpty {
        select(event.keyCode == 125 ? 1 : -1)
        return true
      }
      // A selected row can be hidden by now, for example because it was completed.
      guard flags.isEmpty || flags == .shift, let task = store.task(selected),
        visibleRows.contains(task.id)
      else { return false }
      switch event.keyCode {
      case 48: move(task, out: flags == .shift)
      // Each press deletes one task. Holding the key would go on through the whole list.
      case 51, 117: if !event.isARepeat { removeWithKey(task) }
      case 36: edit(task)
      default: return false
      }
      return true
    }
  #endif
}

#if os(macOS)
  /// Passes on keys while no text is being edited.
  struct RowKeys: NSViewRepresentable {
    /// The task being typed, with the line the cursor should be in.
    let edit: () -> InlineEdit?
    let handle: (NSEvent) -> Bool
    class KeyView: NSView {
      var monitor: Any?
      var edit: () -> InlineEdit? = { nil }
      var handle: ((NSEvent) -> Bool)?
      /// Keys pressed before the field they are meant for is there.
      private var held: [NSEvent] = []
      /// A field that did not show up in time. Nothing waits for it any longer.
      private var missing: UUID?
      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor {
          NSEvent.removeMonitor(monitor)
          self.monitor = nil
        }
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
          guard let self, let window = self.window, window.isKeyWindow, window === event.window
          else { return event }
          if self.hold(event) { return nil }
          // A task being typed can be out of sight, and Backspace must not delete it.
          guard !(window.firstResponder is NSText), self.edit() == nil, self.handle?(event) == true
          else { return event }
          return nil
        }
      }

      /// A new row takes a moment to appear, and fast typing must not lose keys until then.
      private func hold(_ event: NSEvent) -> Bool {
        if held.isEmpty {
          guard isWaiting, !event.modifierFlags.contains(.command) else { return false }
          Task { @MainActor in
            for _ in 0..<200 where isWaiting { try? await Task.sleep(for: .milliseconds(5)) }
            if isWaiting { missing = edit()?.id }
            // Back in line before anything pressed since. Each one can open yet another row.
            let events = held
            held = []
            // Meant for a screen that is gone.
            guard self.window != nil else { return }
            for event in events.reversed() { NSApp.postEvent(event, atStart: true) }
          }
        }
        held.append(event)
        return true
      }
      private var isWaiting: Bool {
        // The editor for the time has the keyboard while it is open.
        guard let edit = edit(), edit.draft == nil, edit.id != missing else { return false }
        let place = InlinePlace(window?.firstResponder)
        return place?.task != edit.id || place?.line != edit.line
      }
    }
    func makeNSView(context: Context) -> KeyView { KeyView() }
    func updateNSView(_ view: KeyView, context: Context) {
      view.edit = edit
      view.handle = handle
    }
  }
#endif
