import SwiftUI

extension ProjectDetail {
  /// Rows in the order they are shown, for keyboard selection.
  var visibleRows: [UUID] {
    func walk(_ items: [WorkItem], _ all: Bool) -> [UUID] {
      items.flatMap { task -> [UUID] in
        let show = all || task.title.localizedCaseInsensitiveContains(query)
        guard show || matches(task) else { return [] }
        let open = !folded.contains(task.id) || !query.isEmpty
        return [task.id] + (open ? walk(store.children(task.id), show) : [])
      }
    }
    return project.groups.flatMap { group -> [UUID] in
      guard !folded.contains(group.id) || !query.isEmpty else { return [] }
      return walk(
        tasks.filter { $0.groupID == group.id && $0.parentID == nil },
        query.isEmpty || group.name.localizedCaseInsensitiveContains(query))
    }
  }
  func select(_ step: Int) {
    let rows = visibleRows
    guard !rows.isEmpty else { return }
    let index = selected.flatMap(rows.firstIndex(of:))
    selected =
      rows[index.map { min(rows.count - 1, max(0, $0 + step)) } ?? (step > 0 ? 0 : rows.count - 1)]
  }
  func move(_ task: WorkItem, out: Bool) {
    if out { store.outdent(task) } else { store.indent(task) }
    if let parent = store.task(task.id)?.parentID { folded.remove(parent) }
    selected = task.id
  }
  func remove(_ task: WorkItem) {
    store.delete(task)
    selected = nil
  }
  func toggle(_ id: UUID) {
    if !folded.insert(id).inserted { folded.remove(id) }
    selected = nil
  }
  func matches(_ task: WorkItem) -> Bool {
    query.isEmpty || task.title.localizedCaseInsensitiveContains(query)
      || store.children(task.id).contains(where: matches)
  }
  var outline: some View {
    ScrollView {
      VStack(spacing: 0) {
        ForEach(project.groups) { group in
          let roots = tasks.filter { $0.groupID == group.id && $0.parentID == nil }
          let all = query.isEmpty || group.name.localizedCaseInsensitiveContains(query)
          if all || roots.contains(where: matches) {
            groupHeader(group, roots: roots).padding(
              .top, group.id == project.groups.first?.id ? 0 : 3)
            if !folded.contains(group.id) || !query.isEmpty {
              if roots.isEmpty {
                Button("Add a task") { add(group: group.id, at: .group(group.id)) }.padding(8)
              } else {
                branch(roots, depth: 0, all: all)
              }
            }
          }
        }
        if project.groups.isEmpty { Button("Add a group") { edit(.group(nil)) } }
        if !query.isEmpty && !tasks.contains(where: matches)
          && !project.groups.contains(where: { $0.name.localizedCaseInsensitiveContains(query) })
        {
          Text("No matching tasks or groups").foregroundStyle(KP.secondary).padding()
        }
      }.padding(.bottom, 40)
    }
  }
  func groupHeader(_ group: TaskGroup, roots: [WorkItem]) -> some View {
    let minutes = Int(
      tasks.filter { $0.groupID == group.id }.reduce(0) { $0 + store.invested($1.id) } / 60)
    let time =
      minutes > 0
      ? KP.duration(minutes) + " invested"
      : KP.duration(roots.reduce(0) { $0 + $1.estimate }) + " planned"
    return HStack(spacing: 8) {
      Button {
        toggle(group.id)
      } label: {
        HStack(spacing: 8) {
          Image(
            systemName: folded.contains(group.id) && query.isEmpty
              ? "chevron.right" : "chevron.down"
          )
          .font(.system(size: 13, weight: .semibold)).foregroundStyle(KP.secondary).frame(width: 16)
          Text(group.name).font(.system(size: 16, weight: .regular)).help(group.name)
          Spacer(minLength: 4)
          Text("\(roots.filter(\.done).count) of \(roots.count) done, " + time).font(
            .system(size: 13)
          ).foregroundStyle(KP.secondary)
        }.contentShape(Rectangle())
      }.buttonStyle(.plain)
      if hovering == group.id {
        Menu {
          groupActions(group)
        } label: {
          Image(systemName: "ellipsis")
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Group options")
      }
    }.lineLimit(1).padding(.leading, 10).frame(height: 40).onHover { hover(group.id, $0) }
      .contextMenu { groupActions(group) }.taskPopover(.group(group.id), edge: .bottom)
  }
  @ViewBuilder func groupActions(_ group: TaskGroup) -> some View {
    Button("Add task…") { add(group: group.id, at: .group(group.id)) }
    Button("Rename group…") { edit(.group(group)) }
    Button("Remove group…") { edit(.remove(group)) }
  }
  func hover(_ id: UUID, _ inside: Bool) {
    if inside { hovering = id } else if hovering == id { hovering = nil }
  }
  func branch(_ items: [WorkItem], depth: Int, all: Bool) -> AnyView {
    let inset: CGFloat = depth < 5 ? 38 : 8
    return AnyView(
      VStack(spacing: 5) {
        ForEach(items) { task in
          let children = store.children(task.id)
          let showAll = all || task.title.localizedCaseInsensitiveContains(query)
          if showAll || matches(task) {
            row(task, expandable: !children.isEmpty)
            if !children.isEmpty && (!folded.contains(task.id) || !query.isEmpty) {
              branch(children, depth: depth + 1, all: showAll)
            }
          }
        }
      }.padding(.leading, inset).background(alignment: .leading) {
        Rectangle().fill(KP.control).frame(width: 2).padding(.leading, inset / 2 - 1)
      })
  }
  func row(_ task: WorkItem, expandable: Bool) -> some View {
    let active = selected == task.id
    let visible = hovering == task.id || active
    let spent = Int(store.invested(task.id) / 60)
    let left =
      task.id == store.current?.id ? Int(ceil(store.remaining / 60)) : task.estimate - spent
    let trailing =
      task.done
      ? KP.duration(spent > 0 ? spent : task.estimate)
      : spent > 0 || task.id == store.current?.id
        ? KP.duration(abs(left)) + (left < 0 ? " over" : " left") : KP.duration(task.minutes)
    return TaskRow(task: task, subtitle: subtitle(task), trailing: trailing)
      .contentShape(Rectangle()).onTapGesture(count: 2) { edit(task) }
      .onTapGesture {
        selected = task.id
        searchFocus = false
      }
      .help(task.title)
      // Drawn over the row so hovering never changes its width.
      .overlay(alignment: .trailing) {
        if visible {
          HStack(spacing: 10) {
            if expandable {
              Button {
                toggle(task.id)
              } label: {
                Image(systemName: folded.contains(task.id) ? "chevron.right" : "chevron.down")
              }.help("Toggle subtasks")
            }
            if !task.done {
              Button {
                focus(task)
              } label: {
                Image(systemName: "play.fill")
              }.help("Start focus")
            }
            Menu {
              actions(task)
            } label: {
              Image(systemName: "ellipsis")
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Task options")
          }.foregroundStyle(.white).padding(.horizontal, 12).frame(maxHeight: .infinity)
            .background(
              task.done ? KP.surface : store.color(task).tint,
              in: RoundedRectangle(cornerRadius: 10))
        }
      }.buttonStyle(.plain).contentShape(Rectangle()).onHover { hover(task.id, $0) }
      .overlay {
        if active {
          RoundedRectangle(cornerRadius: 10).stroke(project.color.ink).allowsHitTesting(false)
        }
      }
      .reorderable(task)
      .contextMenu { actions(task) }.taskPopover(.row(task.id), edge: .bottom)
  }
  func focus(_ task: WorkItem) {
    if store.current?.id != task.id { store.start(task) } else if !store.running { store.resume() }
    store.screen = .focus
  }
  @ViewBuilder func actions(_ task: WorkItem) -> some View {
    Button("Edit task…") { edit(task) }
    Button("Add subtask…") { add(group: task.groupID, parent: task.id, at: .row(task.id)) }
    if !task.done { Button("Start focus") { focus(task) } }
    if !store.children(task.id).isEmpty {
      Button(folded.contains(task.id) ? "Expand" : "Collapse") { toggle(task.id) }
    }
    MoveButtons(task: task).environment(store)
    Button("Indent") { move(task, out: false) }
    Button("Outdent") { move(task, out: true) }.disabled(task.parentID == nil)
    Button("Delete", role: .destructive) { remove(task) }
  }
  func subtitle(_ task: WorkItem) -> String? {
    if task.done { return nil }
    if store.current?.id == task.id {
      if !store.running { return "Focus paused" }
      return store.remaining < 0
        ? "In overtime" : "In focus until " + KP.time(store.now.addingTimeInterval(store.remaining))
    }
    if store.overdue(task), let date = task.deadline {
      return "Overdue since " + date.formatted(.dateTime.weekday(.wide))
    }
    if let start = task.start {
      return store.sessionLabel(start) + "–"
        + KP.time(start.addingTimeInterval(Double(task.minutes) * 60))
    }
    return task.deadline.map { "Due " + $0.formatted(.dateTime.month().day()) }
  }
}

extension Store {
  func sessionLabel(_ date: Date) -> String {
    let d = day(0, from: date)
    let label =
      d == today
      ? "Today"
      : d == day(1)
        ? "Tomorrow"
        : d > today && d < day(7)
          ? date.formatted(.dateTime.weekday(.wide)) : date.formatted(.dateTime.month().day())
    return label + ", " + KP.time(date)
  }
}
