import SwiftUI

/// Every task without a project, ready to be moved to where it belongs.
struct InboxScreen: View {
  @Environment(Store.self) private var store
  @State private var editor = TaskEditor()
  @State private var linger = DoneLinger()
  @State private var doneShown = false
  @State private var hovering: UUID?

  var body: some View {
    let inbox = store.inbox
    // One just ticked off keeps its place for a moment, also when it was the last open subtask.
    let held = Dictionary(
      linger.held.map { ($0.id, $0.touched) }, uniquingKeysWith: { first, _ in first })
    let (rows, done) = inbox.split(keeping: Set(held.keys))
    VStack(spacing: 24) {
      header(inbox)
      if rows.isEmpty && done.isEmpty {
        empty
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 5) {
            if rows.isEmpty { Text("No open tasks.").foregroundStyle(KP.secondary) }
            // One flat list, so a task keeps its row when it moves to another section.
            ForEach(
              lines(store.inboxSections(rows, in: inbox, by: store.data.inboxOrder, held: held))
            ) { line in
              switch line {
              case .title(let title, let count): sectionTitle(title, count)
              case .task(let task): tree(task, in: inbox)
              }
            }
            if !done.isEmpty {
              doneToggle(done.count)
              if doneShown { ForEach(done) { tree($0, in: inbox) } }
            }
          }.padding(.bottom, 40)
        }
      }
    }.padding(.horizontal, 32).padding(.top, 20)
      .environment(editor).finishesEditing { editor.close(in: store) }
  }

  private enum Line: Identifiable {
    case title(String, Int)
    case task(WorkItem)
    var id: String {
      switch self {
      case .title(let title, _): "title:" + title
      case .task(let task): task.id.uuidString
      }
    }
  }
  private func lines(_ sections: [InboxSection]) -> [Line] {
    sections.flatMap { section in
      (section.title.isEmpty ? [] : [Line.title(section.title, section.tasks.count)])
        + section.tasks.map(Line.task)
    }
  }
  private func sectionTitle(_ title: String, _ count: Int) -> some View {
    HStack(spacing: 6) {
      Text(title).fontWeight(.medium).lineLimit(1)
      Text("\(count)").foregroundStyle(KP.secondary)
    }.font(.system(size: 14)).padding(.leading, 11).padding(.top, 12).padding(.bottom, 3)
      .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
  }

  private func header(_ inbox: Inbox) -> some View {
    let count = inbox.openCount
    return HStack(alignment: .top, spacing: 8) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Inbox").font(.system(size: 29, weight: .light))
        Text(count == 1 ? "1 task without a project" : "\(count) tasks without a project")
          .font(.system(size: 14)).foregroundStyle(KP.secondary)
      }
      Spacer()
      if !inbox.roots.isEmpty { orderMenu(inbox) }
      PillButton(title: "New task", icon: "plus", fill: KP.focus, ink: .black) {
        editor.open(TaskDraft(start: store.freeSlot(WorkItem.defaultEstimate)), at: .button, in: store)
      }.keyboardShortcut("n").taskPopover(.button, edge: .bottom)
    }
  }
  private func orderMenu(_ inbox: Inbox) -> some View {
    let order = store.data.inboxOrder
    // Lists are of no use to those who do not sync reminders.
    let choices = InboxOrder.allCases.filter {
      $0 != .list || order == .list || inbox.roots.contains { $0.reminderID != nil }
    }
    let selection = Binding(
      get: { order },
      set: { new in
        withAnimation(KP.motion(.smooth(duration: 0.3))) { store.data.inboxOrder = new }
      })
    return Menu {
      Picker("Sort by", selection: selection) {
        ForEach(choices, id: \.self) { Label($0.name, systemImage: $0.icon).tag($0) }
      }.pickerStyle(.inline)
    } label: {
      Label(order.name, systemImage: "arrow.up.arrow.down")
        .font(.system(size: 14, weight: .medium)).labelStyle(.titleAndIcon)
    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().padding(.horizontal, 14)
      .frame(height: 32).background(KP.raised, in: Capsule())
      .help("Sort the inbox").accessibilityLabel("Sort by " + order.name)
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
    TaskRow(
      task: task, subtitle: detail(task),
      willToggle: { linger.willToggle(task, at: 0, detail: detail(task)) }
    )
      .contentShape(Rectangle()).onTapGesture { edit(task) }.help(task.title)
      // Drawn over the row so hovering never changes its width.
      .overlay(alignment: .trailing) {
        if hovering == task.id {
          HStack(spacing: 12) {
            if !task.done {
              Button {
                store.focus(on: task)
              } label: {
                Image(systemName: "play.fill")
              }.buttonStyle(.plain).help("Start focus")
            }
            Menu {
              destinations(task)
            } label: {
              Label("Move to", systemImage: "folder").font(.system(size: 13))
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
              .help("Move to a project").disabled(store.data.projects.isEmpty)
          }.foregroundStyle(.white).padding(.horizontal, 12).frame(maxHeight: .infinity)
            .background(
              task.done ? KP.surface : store.color(task).tint,
              in: RoundedRectangle(cornerRadius: 10))
        }
      }
      .onHover { inside in
        if inside { hovering = task.id } else if hovering == task.id { hovering = nil }
      }
      // Held over Overview in the sidebar, it can be dropped on the calendar.
      .planDrag(.task(task.id))
      .contextMenu {
        Button("Edit task…") { edit(task) }
        if !task.done { Button("Start focus") { store.focus(on: task) } }
        Menu("Move to") { destinations(task) }.disabled(store.data.projects.isEmpty)
        DetailButtons(task: task).environment(store)
        Button("Delete", role: .destructive) { store.delete(task) }
      }.taskPopover(.row(task.id), edge: .bottom)
  }
  private func isLeaving(_ task: WorkItem) -> Bool { linger.held.contains { $0.id == task.id } }
  private func detail(_ task: WorkItem) -> String? {
    // Where a reminder comes from helps to decide where it belongs.
    linger.detail(task.id) ?? store.inboxDetail(task, by: store.data.inboxOrder)
      ?? (task.done ? nil : store.source(task.listID)?.title)
  }
  private func edit(_ task: WorkItem) {
    // A task just ticked off is about to leave and would take the popover with it.
    guard !isLeaving(task) || !task.done else { return }
    editor.open(TaskDraft(task, store: store), at: .row(task.id), in: store)
  }
  private func destinations(_ task: WorkItem) -> some View {
    ProjectChoices(projects: store.data.projects) { project, group in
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
  func split(keeping kept: Set<UUID> = []) -> (open: [WorkItem], done: [WorkItem]) {
    var open: [WorkItem] = []
    var done: [WorkItem] = []
    for root in roots {
      let stays = rows(of: root).contains { !$0.item.done || kept.contains($0.item.id) }
      if stays { open.append(root) } else { done.append(root) }
    }
    return (open, done)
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
