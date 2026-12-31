import SwiftUI

/// Where to pick a task from: a project, one of its groups, or without a project the inbox.
struct FocusPlace: Hashable {
  var projectID: UUID?
  /// Nil for the whole project.
  var groupID: UUID?

  func covers(_ task: WorkItem) -> Bool {
    task.projectID == projectID && (groupID == nil || task.groupID == groupID)
  }
}

/// Open tasks of one group. The inbox has no groups.
struct FocusList: Identifiable {
  let group: TaskGroup?
  let tasks: [WorkItem]
  var id: UUID? { group?.id }
}

extension Store {
  /// Shows the tasks to pick from. A running timer goes on until another task is started.
  func chooseFocus(in place: FocusPlace? = nil) {
    if let place { focusPlace = place }
    choosing = true
    screen = .focus
  }
  func focus(on block: TimeBlock) {
    answerAlarm(of: block)
    chooseFocus(in: FocusPlace(projectID: block.projectID, groupID: block.groupID))
  }
  /// The next visit begins with what is planned by then.
  func leaveFocus() {
    choosing = false
    if current == nil { focusPlace = nil }
  }

  private var runningBlock: TimeBlock? {
    let archive = data.archive
    return data.blocks.filter {
      $0.start <= minute && $0.end > minute && !archive.contains($0)
    }.max { $0.start < $1.start }
  }
  /// The time block that is running, if the task belongs to it, or its whole project.
  func place(of task: WorkItem) -> FocusPlace {
    if let block = runningBlock, block.covers(task) {
      return FocusPlace(projectID: block.projectID, groupID: block.groupID)
    }
    return FocusPlace(projectID: task.projectID)
  }
  /// What was picked, then what the plan says, then the first place with something to do.
  var currentPlace: FocusPlace {
    if let place = focusPlace {
      guard let id = place.projectID else { return place }
      if let project = activeProjects.first(where: { $0.id == id }) {
        let exists = project.groups.contains { $0.id == place.groupID }
        return exists ? place : FocusPlace(projectID: id)
      }
    }
    if let block = runningBlock {
      return FocusPlace(projectID: block.projectID, groupID: block.groupID)
    }
    if let task = current ?? nextTask, !data.archive.contains(task) { return place(of: task) }
    let places = [FocusPlace()] + activeProjects.map { FocusPlace(projectID: $0.id) }
    return places.first { place in focusLists(in: place).contains { !$0.tasks.isEmpty } }
      ?? FocusPlace()
  }
  /// Every open task at the top level, also those planned for later. The one in focus is left out.
  func focusLists(in place: FocusPlace) -> [FocusList] {
    func open(_ tasks: [WorkItem]) -> [WorkItem] {
      tasks.filter { !ticked($0) && $0.id != draftID && $0.id != data.session?.taskID }
    }
    guard let project = project(place.projectID)?.withoutArchive else {
      return [FocusList(group: nil, tasks: open(inbox.roots))]
    }
    return project.groups.filter { place.groupID == nil || place.groupID == $0.id }
      .map { FocusList(group: $0, tasks: open(roots(in: $0.id))) }
  }
}

/// Everything that can be done in one place. One task is picked, then the focus begins.
struct FocusPicker: View {
  @Environment(Store.self) private var store
  @State private var picked: UUID?
  @State private var draft = ""
  /// The group new tasks go to, when several are shown.
  @State private var target: UUID?
  @State private var linger = DoneLinger()
  @FocusState private var focus: Field?
  private enum Field { case list, title }

  var body: some View {
    let place = store.currentPlace
    let lists = store.focusLists(in: place)
    let selected = selection(lists)
    VStack(alignment: .leading, spacing: 16) {
      if let task = store.current {
        back(to: task) { add(place, group(in: lists)) }
      } else if let finished = store.lastCompleted {
        completed(finished)
      }
      header(place, count: lists.reduce(0) { $0 + $1.tasks.count })
      ScrollViewReader { proxy in
        MarginScroll(margin: 32) {
          LazyVStack(alignment: .leading, spacing: 5) {
            ForEach(lists) { list in section(list, titled: lists.count > 1, selected: selected) }
          }.padding(2)
        }.onChange(of: picked) { _, id in if let id { proxy.scrollTo(id) } }
      }
      footer(place, lists: lists, selected: selected)
    }.frame(maxWidth: 560).padding(.horizontal, 32).padding(.bottom, 24)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .contentShape(Rectangle()).onTapGesture { focus = .list }
      .focusable().focusEffectDisabled().focused($focus, equals: .list)
      .onKeyPress(.upArrow) { step(-1, lists) }
      .onKeyPress(.downArrow) { step(1, lists) }
      .onKeyPress(.return) {
        // A title that was typed is added first.
        guard focus == .list || draft.isEmpty, let selected else { return .ignored }
        startRow(selected)
        return .handled
      }
      .onAppear { focus = .list }
      .finishesEditing(saveTitle)
      .onChange(of: place) {
        picked = nil
        target = nil
      }
  }

  /// The picked task, otherwise the planned one, otherwise the first.
  private func selection(_ lists: [FocusList]) -> WorkItem? {
    let all = lists.flatMap(\.tasks)
    let planned = store.nextTask?.id
    return all.first { $0.id == picked } ?? all.first { $0.id == planned } ?? all.first
  }
  private func step(_ step: Int, _ lists: [FocusList]) -> KeyPress.Result {
    let all = lists.flatMap(\.tasks)
    guard let id = selection(lists)?.id, let i = all.firstIndex(where: { $0.id == id })
    else { return .ignored }
    picked = all[min(all.count - 1, max(0, i + step))].id
    return .handled
  }

  private func back(to task: WorkItem, add: @escaping () -> Void) -> some View {
    HStack(spacing: 12) {
      Text(store.timerText).font(.system(size: 20, weight: .bold)).monospacedDigit()
        .foregroundStyle(store.running ? KP.focus : KP.warning)
      Text(task.title).font(.system(size: 14)).lineLimit(1).help(task.title)
      Spacer(minLength: 8)
      PillButton(title: "Back", fill: KP.control) {
        // Escape gets here too, and must not lose a title that was typed.
        add()
        store.choosing = false
      }.fixedSize().help("Back to the timer").keyboardShortcut(.cancelAction)
    }.padding(.leading, 16).padding(.trailing, 10).frame(height: 52)
      .background(KP.raised, in: RoundedRectangle(cornerRadius: 14))
  }
  private func completed(_ task: WorkItem) -> some View {
    HStack(spacing: 12) {
      Image(systemName: "checkmark.circle.fill").font(.system(size: 26)).foregroundStyle(KP.focus)
        .popIn(KP.focus)
      VStack(alignment: .leading, spacing: 1) {
        Text("Completed").font(.system(size: 12)).foregroundStyle(KP.secondary)
        Text(task.title).font(.system(size: 14, weight: .medium)).lineLimit(1).help(task.title)
      }
    }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).frame(height: 52)
      .background(KP.focusTint, in: RoundedRectangle(cornerRadius: 14))
      .accessibilityElement(children: .combine)
  }

  private func header(_ place: FocusPlace, count: Int) -> some View {
    let project = store.project(place.projectID)?.withoutArchive
    let group = project?.groups.first { $0.id == place.groupID }
    let detail = (project?.groups.count ?? 0) > 1 ? group.map { ", " + $0.name } ?? "" : ""
    return HStack(spacing: 10) {
      Menu {
        Button("Inbox") { store.focusPlace = FocusPlace() }
        Divider()
        ForEach(store.activeProjects) { project in
          let whole = { store.focusPlace = FocusPlace(projectID: project.id) }
          if project.groups.count > 1 {
            Menu(project.name) {
              Button("All groups", action: whole)
              Divider()
              ForEach(project.groups) { group in
                Button(group.name) {
                  store.focusPlace = FocusPlace(projectID: project.id, groupID: group.id)
                }
              }
            }
          } else {
            Button(project.name, action: whole)
          }
        }
      } label: {
        HStack(spacing: 10) {
          Circle().fill(project?.color.ink ?? KP.secondary).frame(width: 10, height: 10)
          Text((project?.name ?? "Inbox") + detail).font(.system(size: 20, weight: .medium))
            .lineLimit(1)
          Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold))
            .foregroundStyle(KP.secondary)
        }.contentShape(Rectangle())
      }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .help("Pick tasks from somewhere else")
      Spacer(minLength: 8)
      Text(count == 1 ? "1 open task" : "\(count) open tasks").font(.system(size: 13))
        .foregroundStyle(KP.secondary).fixedSize()
    }
  }

  @ViewBuilder private func section(
    _ list: FocusList, titled: Bool, selected: WorkItem?
  ) -> some View {
    let key = list.id?.uuidString ?? ""
    let rows = linger.rows(list.tasks, in: key, store: store) { $0 }
    if titled, let group = list.group {
      Text(group.name).font(.system(size: 13)).foregroundStyle(KP.secondary).lineLimit(1)
        .padding(.leading, 11).padding(.top, 8).accessibilityAddTraits(.isHeader)
    }
    if rows.isEmpty {
      Text("No open tasks").font(.system(size: 13)).foregroundStyle(KP.secondary)
        .padding(.leading, 11).padding(.vertical, 4)
    }
    ForEach(rows) { task in
      let active = task.id == selected?.id
      TaskRow(
        task: task, subtitle: store.status(task),
        willToggle: { linger.willToggle(task, in: key, among: rows) }
      ).help(task.title).contentShape(Rectangle())
        .overlay {
          RoundedRectangle(cornerRadius: 10)
            .strokeBorder(store.color(task).ink, lineWidth: 2).opacity(active ? 1 : 0)
            .allowsHitTesting(false)
        }
        .onTapGesture {
          guard !task.done else { return }
          // Clicking the picked task once more starts it.
          #if os(macOS)
            if active, (NSApp.currentEvent?.clickCount ?? 1) > 1 { return startRow(task) }
          #endif
          picked = task.id
          focus = .list
        }
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityAction { picked = task.id }
        .contextMenu { if !task.done { Button("Start focus") { startRow(task) } } }
        .id(task.id)
    }
  }

  private func footer(
    _ place: FocusPlace, lists: [FocusList], selected: WorkItem?
  ) -> some View {
    let groups = lists.compactMap(\.group)
    let group = group(in: lists)
    let title = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    let name = title.isEmpty ? selected?.title : title
    return HStack(spacing: 12) {
      HStack(spacing: 10) {
        Image(systemName: "plus").foregroundStyle(KP.secondary)
        TextField(
          "New task", text: $draft, prompt: Text("Add a task").foregroundStyle(KP.secondary)
        ).textFieldStyle(.plain).focused($focus, equals: .title)
          .onSubmit { add(place, group) }
          #if os(macOS)
            // During a session, Escape goes to the Back button instead.
            .onExitCommand { add(place, group) }
          #endif
        if groups.count > 1, let group {
          Menu(group.name) {
            ForEach(groups) { group in Button(group.name) { target = group.id } }
          }.menuStyle(.button).buttonStyle(.plain).foregroundStyle(KP.secondary).fixedSize()
            .help("The group new tasks go to")
        }
      }.font(.system(size: 14)).padding(.horizontal, 13).frame(height: 38)
        .inputBox(active: focus == .title)
      PillButton(title: "Start focus", icon: "play.fill", fill: KP.focus, ink: .black) {
        if let task = add(place, group) ?? selected { store.start(task) }
      }.fixedSize().disabled(name == nil).opacity(name == nil ? 0.4 : 1)
        .help(name.map { "Start with " + $0 } ?? "Add a task first")
    }
  }
  /// The group a new task goes to.
  private func group(in lists: [FocusList]) -> TaskGroup? {
    let groups = lists.compactMap(\.group)
    return groups.first { $0.id == target } ?? groups.first
  }
  private func startRow(_ task: WorkItem) {
    saveTitle()
    store.start(task)
  }
  private func saveTitle() {
    guard !draft.isEmpty else { return }
    let place = store.currentPlace
    add(place, group(in: store.focusLists(in: place)))
  }
  @discardableResult private func add(_ place: FocusPlace, _ group: TaskGroup?) -> WorkItem? {
    let title = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    draft = ""
    focus = .title
    guard !title.isEmpty else { return nil }
    let task = store.undoable("New Task") {
      store.addTask(title, projectID: place.projectID, groupID: group?.id)
    }
    picked = task.id
    return task
  }
}
