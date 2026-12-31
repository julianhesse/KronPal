import SwiftUI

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
  /// What a new entry becomes.
  enum Kind { case task, event, project }
  var draft: TaskDraft?
  /// Set instead of `draft` while an event is edited.
  var event: EventDraft?
  var isOpen: Bool { draft != nil || event != nil }
  /// Also counts the popover of a time block, which has nothing to save.
  var hasPopover: Bool { isOpen || openBlock != nil }
  var kind: Kind { event != nil ? .event : draft?.reserves == true ? .project : .task }
  /// What the new event was before, as a task has more to it, such as its tags.
  @ObservationIgnored private(set) var switched: TaskDraft?
  /// The same for an event that became a task or time for a project, with its calendar and alert.
  @ObservationIgnored private(set) var switchedEvent: EventDraft?
  /// Whether a new task can become an event or time for a project.
  @ObservationIgnored var offersKinds = false
  private(set) var anchor: Anchor?
  /// The time block whose popover is open. Its changes are saved right away.
  private(set) var openBlock: Anchor?
  /// Counts openings, so a popover that is still closing notices when it is opened again.
  private(set) var openings = 0
  /// False for a moment after `presentLater`.
  private var presents = true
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
  func open(
    _ new: TaskDraft, at place: Anchor, in store: Store, switchedFrom old: EventDraft? = nil
  ) {
    close(in: store)
    deselect()
    draft = new
    switchedEvent = old
    anchor = place
    openings += 1
    if case .block(let id, _) = place { selected = id }
  }
  func open(
    _ new: EventDraft, at place: Anchor, in store: Store, switchedFrom old: TaskDraft? = nil
  ) {
    close(in: store)
    deselect()
    event = new
    switched = old
    anchor = place
    openings += 1
    if case .block(let id, _) = place { selected = id }
  }
  /// Goes on with an event that could not be saved, at the event itself if it is still there.
  func reopen(_ unsaved: UnsavedEvent, in store: Store) {
    store.dropUnsaved(unsaved.id)
    let draft = unsaved.draft.renewed(in: store)
    let place: Anchor =
      if let event = draft.original, store.canEdit(event) {
        .block(event.id, store.day(0, from: event.start))
      } else { .slot(store.day(0, from: draft.start)) }
    open(draft, at: place, in: store)
  }
  /// Keeps what was typed, and the time.
  func makeEvent(in store: Store) {
    guard let old = draft else { return }
    var new = switchedEvent ?? EventDraft(start: old.start, in: store)
    (new.start, new.length, new.title, new.notes) = (old.start, old.length, old.title, old.notes)
    (draft, event, switched) = (nil, new, old)
  }
  func makeTask() {
    if draft?.reserves == true { draft?.reserves = false }
    guard let old = event else { return }
    var new = switched ?? TaskDraft(start: old.start)
    (new.start, new.title, new.notes) = (old.start, old.title, old.notes)
    // The estimate follows, unless it was different on purpose.
    new.length = old.length
    new.scheduled = true
    // It may have been time for a project before it was an event.
    new.reserves = false
    (draft, event, switched, switchedEvent) = (new, nil, nil, old)
  }
  /// Time for a project, which keeps the project that was picked for the task.
  func makeProject(in store: Store) {
    makeTask()
    guard var new = draft, new.taskID == nil else { return }
    if !new.scheduled {
      new.scheduled = true
      new.length = TimeBlock.defaultLength
      new.start = store.freeSlot(new.length)
    }
    // With only one project there is nothing to choose.
    let projects = store.activeProjects
    if new.projectID == nil, projects.count == 1 { new.projectID = projects[0].id }
    if (store.project(new.projectID)?.withoutArchive.groups.count ?? 0) < 2 { new.groupID = nil }
    new.reserves = true
    draft = new
  }
  func showBlock(_ id: UUID, on day: Date, in store: Store) {
    close(in: store)
    selected = id
    openBlock = .block(id, day)
    openings += 1
  }
  /// For a popover that was closed just before it was opened again. SwiftUI ignores that while it
  /// is still closing it, so the popover appears one step later than everything else.
  func presentLater() {
    presents = false
    DispatchQueue.main.async { self.presents = true }
  }
  func shows(_ place: Anchor) -> Bool { presents && anchor == place }
  func select(_ id: UUID) { selected = id }
  func deselect() { selected = nil }
  func close(in store: Store, save: Bool = true) {
    if openBlock != nil {
      openBlock = nil
      noteClosed()
    }
    (switched, switchedEvent) = (nil, nil)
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
    if new || old.reserves { create(old, in: store) } else { old.save(in: store) }
  }
  /// Escape drops what was changed about a task, but keeps a new one that has a name.
  func escape(in store: Store) { close(in: store, save: draft?.taskID == nil && event?.original == nil) }
  /// Deletes a task and closes its popover. What was typed there comes back with undo.
  func delete(_ task: WorkItem, in store: Store) {
    close(in: store)
    if selected == task.id { deselect() }
    store.delete(task)
  }
  /// Saves what was made on the calendar and selects it, so that it can be resized right away.
  func create(_ new: TaskDraft, in store: Store) {
    if new.reserves {
      // Without a project there is nothing to set time aside for.
      guard let project = new.projectID, store.canReserve(project, group: new.groupID)
      else { return deselect() }
      selected =
        store.reserve(project, group: new.groupID, start: new.start, length: new.length).id
      return
    }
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
  /// Lists select the next task afterwards, so holding the keys must not delete that one too.
  func deletesTask(_ delete: @escaping () -> Void) -> some View {
    background {
      Button("Delete task") {
        #if os(macOS)
          if let event = NSApp.currentEvent, event.type == .keyDown, event.isARepeat { return }
        #endif
        delete()
      }.keyboardShortcut("d").opacity(0)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
  }
  /// `isDetail` is for text about a task that undo or delete could take away.
  func finishesEditing(isDetail: Bool = false, _ finish: @escaping () -> Void) -> some View {
    modifier(FinishesEditing(isDetail: isDetail, finish: finish))
  }
}

extension TaskEditor {
  /// A popover without a text field reports a press outside of it before `ResizeArea` sees the press.
  /// That one has to know that the popover was still open, or it ignores the drag that begins there.
  fileprivate func afterPress(_ close: @escaping () -> Void) {
    #if os(macOS)
      if NSApp.currentEvent?.type == .leftMouseDown {
        // By then something else may be open at the same place.
        DispatchQueue.main.async { [openings] in if openings == self.openings { close() } }
        return
      }
    #endif
    close()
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
        get: { editor.shows(place) },
        set: {
          guard !$0 else { return }
          editor.afterPress { if editor.shows(place) { editor.close(in: store) } }
        }), arrowEdge: edge
    ) {
      EditorPopover(place: place, kind: editor.kind)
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
        set: {
          guard !$0 else { return }
          editor.afterPress { if editor.openBlock == place { editor.close(in: store) } }
        }),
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
