import SwiftUI

/// Every task without a project, ready to be moved to where it belongs.
struct InboxScreen: View, RowEditing {
  @Environment(Store.self) var store
  @State var inline: InlineEdit?
  @State var selected: UUID?
  /// The task the new one was started from with Return.
  @State private var previous: UUID?
  @State private var editor = TaskEditor()
  @State private var linger = DoneLinger()
  @State private var doneShown = false
  @State private var hovering: UUID?

  var body: some View {
    let inbox = store.inbox
    let (lines, done) = content(inbox)
    VStack(spacing: 24) {
      header(inbox)
      if lines.isEmpty && done.isEmpty {
        empty
      } else {
        ScrollViewReader { scroller in
          MarginScroll(margin: 32) {
            LazyVStack(alignment: .leading, spacing: 5) {
              if lines.isEmpty { Text("No open tasks.").foregroundStyle(KP.secondary) }
              // One flat list, so a task keeps its row when it moves to another section.
              ForEach(lines) { line in
                switch line {
                case .title(let title, let count, _): SectionTitle(title: title, count: count)
                case .task(let task): tree(task, in: inbox)
                }
              }
              if !done.isEmpty {
                doneToggle(done.count)
                if doneShown { ForEach(done) { tree($0, in: inbox) } }
              }
            }.padding(.top, 1).padding(.bottom, 40)
          }.task(id: place(in: lines)) {
            guard let id = inline?.id ?? selected else { return }
            // The row has to be laid out first. Those far away only exist once they are near.
            try? await Task.sleep(for: .milliseconds(30))
            guard !Task.isCancelled else { return }
            if store.task(id)?.parentID == nil { scroller.scrollTo(id.uuidString) }
            scroller.scrollTo(OutlineItem.task(id))
          }
        }
      }
    }.padding(.horizontal, 32).padding(.top, 20)
      .environment(editor).finishesEditing { endEditing() }.finishes(editor, in: store)
      .finishesEditing(isDetail: true, endDetails)
      .deletesTask {
        guard editor.draft == nil, inline?.draft == nil,
          let task = store.task(inline?.id ?? selected), visibleRows.contains(task.id)
        else { return }
        remove(task)
      }
      #if os(macOS)
        .background(
          RowKeys(edit: { inline }) { event in editor.draft == nil && press(event) })
      #endif
  }

  var visibleRows: [UUID] {
    let inbox = store.inbox
    let (lines, done) = content(inbox)
    let open = lines.compactMap { if case .task(let task) = $0 { task } else { nil } }
    return (open + (doneShown ? done : [])).flatMap { inbox.rows(of: $0).map(\.item.id) }
  }
  /// The lines to show, and the finished tasks for the end of the list.
  private func content(_ inbox: Inbox) -> (lines: [ListLine], done: [WorkItem]) {
    // One just ticked off keeps its place for a moment, also when it was the last open subtask.
    let held = Dictionary(
      linger.held.map { ($0.id, $0.touched) }, uniquingKeysWith: { first, _ in first })
    let (rows, done) = inbox.split(keeping: Set(held.keys))
    // Where a new task belongs is only known once it is finished. Until then it is on top.
    let new = rows.filter { $0.id == store.draftID }
    let sections = store.inboxSections(
      rows.filter { $0.id != store.draftID }, in: inbox, by: store.data.inboxOrder, held: held)
    return (new.map(ListLine.task) + ListLine.lines(sections), done)
  }
  /// The row to keep in view. Editing can move it, for example when sorted by importance.
  private struct Place: Equatable {
    let task: UUID?
    let index: Int?
  }
  private func place(in lines: [ListLine]) -> Place {
    guard let id = inline?.id else { return Place(task: selected, index: nil) }
    return Place(task: id, index: lines.firstIndex { $0.id == id.uuidString })
  }
  func add(below task: WorkItem) {
    defer { previous = task.id }
    if let first = store.children(task.id).first(where: { !$0.done }) {
      add(at: DropMark(item: .task(first.id), edge: .top))
    } else {
      add(at: task.parentID == nil ? nil : DropMark(item: .task(task.id), edge: .bottom))
    }
  }
  private func add(at mark: DropMark?) {
    endEditing()
    previous = nil
    begin(store.beginDraft(in: nil, at: mark))
  }
  func nest(_ task: WorkItem, out: Bool) {
    if out || task.parentID != nil {
      return out ? store.outdent(task) : store.indent(task)
    }
    // The list is sorted, so the task above is the one on screen. A new one is on top of it and
    // goes below the one it was started from.
    let rows = visibleRows.filter { $0 == task.id || store.task($0)?.parentID == nil }
    let row = rows.firstIndex(of: task.id).flatMap { $0 > 0 ? rows[$0 - 1] : nil }
    guard let above = store.task(task.id == store.draftID ? previous : row),
      above.projectID == nil, store.settled(above) == store.settled(task)
    else { return }
    store.undoable("Indent") {
      _ = store.place(task.id, at: DropMark(item: .task(above.id), edge: nil))
    }
  }

  private func header(_ inbox: Inbox) -> some View {
    let isTyping = inbox.roots.contains { $0.id == store.draftID }
    let count = inbox.openCount - (isTyping ? 1 : 0)
    return HStack(alignment: .top, spacing: 8) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Inbox").font(.system(size: 29, weight: .light))
        Text(count == 1 ? "1 task without a project" : "\(count) tasks without a project")
          .font(.system(size: 14)).foregroundStyle(KP.secondary)
      }
      Spacer()
      if !inbox.roots.isEmpty { orderMenu(inbox) }
      PillButton(title: "New task", icon: "plus", fill: KP.focus, ink: .black) {
        add(at: nil)
      }.keyboardShortcut("n")
    }
  }
  private func orderMenu(_ inbox: Inbox) -> some View {
    @Bindable var store = store
    // Lists are of no use to those who do not sync reminders.
    let choices = TaskOrder.allCases.filter {
      switch $0 {
      case .match, .project: false
      case .list:
        store.data.inboxOrder == .list || inbox.roots.contains { $0.reminderID != nil }
      default: true
      }
    }
    return OrderMenu(order: $store.data.inboxOrder, choices: choices)
  }
  private var empty: some View {
    VStack(spacing: 8) {
      Image(systemName: "tray").font(.system(size: 30, weight: .light))
      Text("Your inbox is empty").font(.system(size: 16))
      Text("Tasks without a project wait here until you move them.").font(.system(size: 13))
    }.foregroundStyle(KP.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
  }
  private func doneToggle(_ count: Int) -> some View {
    Button {
      doneShown.toggle()
    } label: {
      HStack(spacing: 8) {
        Image(systemName: doneShown ? "chevron.down" : "chevron.right")
          .font(.system(size: 11, weight: .semibold)).frame(width: 16)
        Text("\(count) done").font(.system(size: 13))
        Spacer(minLength: 0)
      }.foregroundStyle(KP.secondary).padding(.horizontal, 11).frame(height: 28)
        .contentShape(Rectangle())
    }.buttonStyle(.plain).help(doneShown ? "Hide done tasks" : "Show done tasks")
  }

  private func tree(_ task: WorkItem, in inbox: Inbox) -> some View {
    VStack(spacing: 5) {
      ForEach(inbox.rows(of: task), id: \.item.id) { item, depth in
        row(item).padding(.leading, CGFloat(min(depth, 5)) * 28)
      }
    }
  }
  private func row(_ task: WorkItem) -> some View {
    Group {
      if inline?.id == task.id {
        inlineRow(task)
      } else if selected == task.id, !isLeaving(task) || !task.done {
        // Where a reminder comes from helps to decide where it belongs.
        SelectedTaskRow(
          task: task, trailing: task.done ? nil : store.source(task.listID)?.title,
          willToggle: { willToggle(task) }, edit: { edit(task) },
          deselect: { if selected == task.id, inline == nil { selected = nil } }
        ) {
          options(task)
        }
      } else {
        compactRow(task)
      }
    }
      .contentShape(Rectangle()).onTapGesture { click(task) }.help(task.title)
      .buttonStyle(.plain)
      .overlay {
        if selected == task.id {
          RoundedRectangle(cornerRadius: 10).stroke(store.color(task).ink)
            .allowsHitTesting(false)
        }
      }
      .onHover { inside in
        if inside { hovering = task.id } else if hovering == task.id { hovering = nil }
      }
      // Held over Overview in the sidebar, it can be dropped on the calendar.
      .planDrag(.task(task.id))
      .contextMenu { actions(task) }
      .taskPopover(.row(task.id), edge: .bottom).id(OutlineItem.task(task.id))
  }
  private func compactRow(_ task: WorkItem) -> some View {
    TaskRow(task: task, subtitle: detail(task), willToggle: { willToggle(task) })
      // Drawn over the row so hovering never changes its width.
      .overlay(alignment: .trailing) {
        if hovering == task.id || selected == task.id {
          HStack(spacing: 12) {
            if !task.done {
              Button {
                store.focus(on: task)
              } label: {
                Image(systemName: "play.fill")
              }.help("Start focus")
            }
            Menu {
              destinations(task)
            } label: {
              Label("Move to", systemImage: "folder").font(.system(size: 13))
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
              .help("Move to a project").disabled(store.activeProjects.isEmpty)
            options(task)
          }.foregroundStyle(.white).padding(.horizontal, 12).frame(maxHeight: .infinity)
            .background(
              task.done ? KP.surface : store.color(task).tint,
              in: RoundedRectangle(cornerRadius: 10))
        }
      }
  }
  private func options(_ task: WorkItem) -> some View {
    Menu {
      actions(task)
    } label: {
      Image(systemName: "ellipsis")
    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Task options")
  }
  @ViewBuilder private func actions(_ task: WorkItem) -> some View {
    Button("Edit") { edit(task) }
    Button("All details…") { details(task) }
    Button("Add subtask") { add(at: DropMark(item: .task(task.id), edge: nil)) }
    if !task.done {
      Button("Start focus") {
        endEditing()
        store.focus(on: task)
      }
    }
    Menu("Move to") { destinations(task) }.disabled(store.activeProjects.isEmpty)
    DetailButtons(task: task) {
      endEditing()
    } copied: {
      selected = $0.id
    }.environment(store)
    Button("Delete", role: .destructive) { remove(task) }
  }
  private func willToggle(_ task: WorkItem) {
    linger.willToggle(task, at: 0, detail: detail(task))
  }
  private func isLeaving(_ task: WorkItem) -> Bool { linger.held.contains { $0.id == task.id } }
  private func detail(_ task: WorkItem) -> String? {
    // Where a reminder comes from helps to decide where it belongs.
    linger.detail(task.id) ?? store.detail(task, by: store.data.inboxOrder)
      ?? (task.done ? nil : store.source(task.listID)?.title)
  }
  private func details(_ task: WorkItem) {
    endEditing()
    // A task just ticked off is about to leave and would take the popover with it.
    guard let task = store.task(task.id), !isLeaving(task) || !task.done else { return }
    selected = task.id
    editor.open(TaskDraft(task, store: store), at: .row(task.id), in: store)
  }
  private func destinations(_ task: WorkItem) -> some View {
    ProjectChoices(projects: store.activeProjects) { project, group in
      endEditing()
      withAnimation(KP.motion(.smooth(duration: 0.3))) {
        store.file(task, projectID: project, groupID: group)
      }
    }
  }
}

/// Menu entries for every project, with a submenu where there is a choice of groups.
struct ProjectChoices: View {
  let projects: [Project]
  let pick: (UUID, UUID?) -> Void
  var body: some View {
    ForEach(projects) { project in
      if project.groups.count > 1 {
        Menu(project.name) {
          ForEach(project.groups) { group in Button(group.name) { pick(project.id, group.id) } }
        }
      } else {
        Button(project.name) { pick(project.id, project.groups.first?.id) }
      }
    }
  }
}

/// The tasks without a project. Reminders can bring in hundreds, so subtasks are looked up in an
/// index instead of searching all tasks for each one.
struct Inbox {
  /// Top-level tasks, newest first.
  let roots: [WorkItem]
  private let children: [UUID: [WorkItem]]

  init(_ tasks: [WorkItem]) {
    var children: [UUID: [WorkItem]] = [:]
    for task in tasks {
      if let parent = task.parentID { children[parent, default: []].append(task) }
    }
    self.children = children
    let loose = tasks.filter { $0.projectID == nil }
    let ids = Set(loose.map(\.id))
    // A subtask whose parent is gone or lives in a project would otherwise not show up anywhere.
    roots = loose.reversed().filter { $0.parentID.map(ids.contains) != true }
  }
  /// The task followed by its subtasks at any depth.
  func rows(of task: WorkItem, depth: Int = 0) -> [(item: WorkItem, depth: Int)] {
    [(task, depth)] + (children[task.id] ?? []).flatMap { rows(of: $0, depth: depth + 1) }
  }
  /// Tasks are done once nothing below them is open. Those with a kept row still count as open.
  /// The done ones come last finished first.
  func split(keeping kept: Set<UUID> = []) -> (open: [WorkItem], done: [WorkItem]) {
    var open: [WorkItem] = []
    var done: [WorkItem] = []
    for root in roots {
      let stays = rows(of: root).contains { !$0.item.done || kept.contains($0.item.id) }
      if stays { open.append(root) } else { done.append(root) }
    }
    return (open, done.lastFinishedFirst())
  }
  var openCount: Int { split().open.count }
}

extension Store {
  var inbox: Inbox { Inbox(data.tasks) }
  /// Moves a task out of the inbox, together with its subtasks.
  func file(_ item: WorkItem, projectID: UUID, groupID: UUID?) {
    undoable("Move") { assign(item, projectID: projectID, groupID: groupID) }
  }
}
